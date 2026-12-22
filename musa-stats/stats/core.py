"""The @stat registry, the Query helper and the prebuilt view specs.

An endpoint is one decorated function:

    @stat("top-tracks", title="Top tracks", params={"by": ["listens", "minutes"]},
          fields="id title listens", view=BarList(label="title", value="listens"))
    def top_tracks(q: Query, by="listens"):
        return q.rows(f"SELECT ... FROM {q.plays} p WHERE {q.where} ...")

The decorator registers GET /api/stats/<name> and GET /views/<name>, checks the
shared period and count parameters and the endpoint's own parameters, and adds
the endpoint to the catalog at GET /api/stats. A function returns a list for
an "items" response or a dict for an "item" response.
"""
import inspect
import json
import re
from dataclasses import dataclass, field
from datetime import date, timedelta

from db import TZ_NAME

from .fields import FIELDS

PERIODS = {"7d": 7, "30d": 30, "90d": 90, "365d": 365}
PERIOD_NAMES = [*PERIODS, "year", "all"]
COUNT_MODES = ["listens", "all"]
BUCKETS = ["day", "week", "month"]
JSON_COLUMNS = {"artist_names", "context", "events"}

# SQL for minutes played by the rows of a GROUP BY, rounded to 0.1.
MINUTES = "ROUND(COALESCE(SUM(p.ms_played), 0) / 60000.0, 1)"


class ParamError(ValueError):
    """A request parameter is invalid. The response is 400 with this message."""


# Prebuilt views. Each type is one JavaScript function in static/views/.
class View:
    type = None

    def __init__(self, **options):
        self.options = options

    def to_json(self):
        return {"type": self.type, **self.options}


def view_type(name):
    return type(name, (View,), {"type": name})


Tiles = view_type("Tiles")
BarList = view_type("BarList")
Line = view_type("Line")
Bar = view_type("Bar")
Heatmap = view_type("Heatmap")
Histogram = view_type("Histogram")
Donut = view_type("Donut")
Calendar = view_type("Calendar")
# Stacked shares per bucket: series names the nested list, label and value its fields.
Stack = view_type("Stack")


@dataclass
class Period:
    name: str
    start: date
    end: date
    previous: tuple | None

    @property
    def days(self):
        return (self.end - self.start).days + 1


def parse_date(value, what):
    try:
        return date.fromisoformat(value)
    except (TypeError, ValueError):
        raise ParamError(f"{what} must be a date in the form YYYY-MM-DD")


EARLIEST_DATE = date(2000, 1, 1)
# Larger counts are no use, and SQLite's integers end at 2**63.
MAX_INT_PARAM = 10**6


def resolve_period(args, today, earliest, default="30d"):
    """Turn period, from and to into a concrete date range.

    `today` is the current date in Helsinki. `earliest` is the first play
    date, or None without plays, and starts period=all.
    """
    name = args.get("period")
    start, end = args.get("from"), args.get("to")
    if start or end:
        if name:
            raise ParamError("use either period or from and to, not both")
        end = parse_date(end, "to") if end else today
        start = parse_date(start, "from") if start else max(min(earliest or end, end), EARLIEST_DATE)
        name = "custom"
    else:
        name = name or default
        end = today
        if name in PERIODS:
            start = today - timedelta(days=PERIODS[name] - 1)
        elif name == "year":
            start = date(today.year, 1, 1)
        elif name == "all":
            # A play from a wrong phone clock can be dated 1970.
            start = max(min(earliest or today, today), EARLIEST_DATE)
        else:
            raise ParamError(f"period must be one of {', '.join(PERIOD_NAMES)}")
    if start > end:
        raise ParamError("from must not be after to")
    # Far-off dates overflow the date maths, and a range of millenia in day
    # buckets would take all the memory.
    if start < EARLIEST_DATE:
        raise ParamError(f"from must not be before {EARLIEST_DATE.isoformat()}")
    if end > today + timedelta(days=366):
        raise ParamError("to must not be more than a year from today")
    previous = None
    if name != "all":
        length = (end - start).days + 1
        previous = (start - timedelta(days=length), start - timedelta(days=1))
    return Period(name, start, end, previous)


def bucket_start(d, bucket):
    if bucket == "week":
        return d - timedelta(days=d.weekday())
    if bucket == "month":
        return d.replace(day=1)
    return d


def next_bucket(d, bucket):
    if bucket == "week":
        return d + timedelta(days=7)
    if bucket == "month":
        return (d.replace(day=28) + timedelta(days=4)).replace(day=1)
    return d + timedelta(days=1)


class Query:
    """What an endpoint function gets: the resolved period, the counting mode
    and helpers for SQL and for the response.

    - `q.plays` is the view to read counted plays from: `listens`, or
      `all_plays` with count=all. Use it as `FROM {q.plays} p`.
    - `q.counted` is an SQL expression that is true for a counted play, for
      queries that read `all_plays` because they also need skips.
    - `q.counted_minutes` sums the minutes of the counted plays in such a query.
    - `q.where` limits `p` to the period, `q.where_prev` to the previous one.
    - `q.info` holds extra top-level response keys, such as the bucket size.
    """

    def __init__(self, conn, period, count="listens", today=None):
        self.conn = conn
        self.period = period
        self.count = count
        self.today = today
        self.tz = TZ_NAME
        self.plays = "listens" if count == "listens" else "all_plays"
        self.counted = "p.is_listen" if count == "listens" else "1"
        # Minutes of the counted plays, for queries on all_plays.
        self.counted_minutes = (f"ROUND(COALESCE(SUM(CASE WHEN {self.counted} THEN p.ms_played END), 0)"
                                " / 60000.0, 1)")
        self.start = period.start.isoformat()
        self.end = period.end.isoformat()
        self.where = self.between(self.start, self.end)
        self.previous = (None if period.previous is None
                         else tuple(d.isoformat() for d in period.previous))
        self.where_prev = self.between(*self.previous) if self.previous else "0"
        self.info = {}

    @staticmethod
    def between(start, end, column="p.local_date"):
        # Dates come from date.isoformat(), so inlining them is safe.
        start, end = date.fromisoformat(str(start)).isoformat(), date.fromisoformat(str(end)).isoformat()
        return f"{column} BETWEEN '{start}' AND '{end}'"

    def rows(self, sql, *params):
        out = []
        for row in self.conn.execute(sql, params):
            item = dict(row)
            for key in JSON_COLUMNS & item.keys():
                if isinstance(item[key], str):
                    item[key] = json.loads(item[key])
            out.append(item)
        return out

    def one(self, sql, *params):
        rows = self.rows(sql, *params)
        return rows[0] if rows else None

    def value(self, sql, *params):
        row = self.conn.execute(sql, params).fetchone()
        return row[0] if row else None

    @staticmethod
    def bucket_sql(bucket, column="p.local_date"):
        """SQL for the first day of the bucket a date falls in."""
        if bucket == "week":
            return f"date({column}, '-' || ((CAST(strftime('%w', {column}) AS INTEGER) + 6) % 7) || ' days')"
        if bucket == "month":
            return f"substr({column}, 1, 7) || '-01'"
        if bucket == "day":
            return column
        raise ParamError(f"bucket must be one of {', '.join(BUCKETS)}")

    def buckets(self, bucket, start=None, end=None):
        """First days of all buckets that overlap the period, oldest first."""
        start = date.fromisoformat(start or self.start)
        end = date.fromisoformat(end or self.end)
        out, d = [], bucket_start(start, bucket)
        while d <= end:
            out.append(d.isoformat())
            d = next_bucket(d, bucket)
        return out

    def fill(self, rows, bucket, zero, key="t", start=None, end=None):
        """Zero-fill a time series: one row per bucket, in order."""
        by_key = {r[key]: r for r in rows}
        return [{key: t, **zero, **{k: v for k, v in by_key.get(t, {}).items() if k != key}}
                for t in self.buckets(bucket, start, end)]

    def auto_bucket(self, start=None, end=None):
        """Day buckets up to 31 days, weeks up to 400 days, then months."""
        days = (date.fromisoformat(end or self.end) - date.fromisoformat(start or self.start)).days + 1
        return "day" if days <= 31 else "week" if days <= 400 else "month"

    def period_json(self):
        return {
            "name": self.period.name,
            "from": self.start,
            "to": self.end,
            "days": self.period.days,
            "tz": self.tz,
            "count": self.count,
            "previous": ({"from": self.previous[0], "to": self.previous[1]}
                         if self.previous else None),
        }


@dataclass
class Stat:
    name: str
    title: str
    description: str
    func: object
    params: dict
    defaults: dict
    fields: dict
    returns: str
    views: list
    kind: str | None
    counting: bool
    default_period: str
    path_params: list = field(default_factory=list)

    def catalog(self):
        return {
            "name": self.name,
            "title": self.title,
            "description": self.description,
            "path": f"/api/stats/{self.name}",
            "view_path": f"/views/{self.name}",
            "path_params": self.path_params,
            "params": {k: param_json(spec, self.defaults.get(k)) for k, spec in self.params.items()},
            "default_period": self.default_period,
            "counting": self.counting,
            "returns": self.returns,
            "kind": self.kind,
            "fields": self.fields,
            "views": [v.to_json() for v in self.views],
        }


REGISTRY: dict[str, Stat] = {}


def param_json(spec, default):
    if isinstance(spec, (list, tuple)):
        return {"type": "string", "choices": list(spec), "default": default}
    return {"type": {int: "integer", str: "string", bool: "boolean"}[spec], "default": default}


def resolve_fields(spec):
    if isinstance(spec, str):
        spec = spec.split()
    out = {}
    for name in spec:
        if isinstance(spec, dict) and spec[name] is not None:
            out[name] = spec[name]
        elif name in FIELDS:
            out[name] = FIELDS[name]
        else:
            raise KeyError(f"field {name!r} is not in stats/fields.py; add it there or pass a dict")
    return out


def stat(name, *, title, fields, params=None, view=None, returns="items", kind=None,
         counting=True, default_period="30d", description=None):
    """Register a stats endpoint. See the module docstring.

    - `params` maps a parameter name to a list of allowed values, or to int,
      str or bool. Defaults come from the function signature.
    - `fields` names the returned fields, as a space-separated string of
      names from stats/fields.py or as a dict of name to field spec.
    - `view` is one View or a list of them. Optional.
    - `returns` is "items" for a list or "item" for one object.
    - `kind` is "track", "album" or "artist" when items are those. A function
      whose kind depends on a parameter sets `q.info["kind"]` instead.
    - `counting=False` marks an endpoint that ignores count=all.
    - Path parameters go in the name, as in "track/<id>/dates".
    """
    def decorate(func):
        if name in REGISTRY:
            raise ValueError(f"stats endpoint {name!r} is registered twice")
        sig = inspect.signature(func)
        defaults = {k: p.default for k, p in sig.parameters.items()
                    if p.default is not inspect.Parameter.empty}
        doc = inspect.getdoc(func) or ""
        views = [] if view is None else list(view) if isinstance(view, (list, tuple)) else [view]
        REGISTRY[name] = Stat(
            name=name, title=title, description=description or doc.split("\n\n")[0].replace("\n", " "),
            func=func, params=dict(params or {}), defaults=defaults,
            fields=resolve_fields(fields), returns=returns, views=views, kind=kind,
            counting=counting, default_period=default_period,
            path_params=re.findall(r"<(\w+)>", name),
        )
        return func
    return decorate


def parse_params(st, args):
    out = {}
    for key, spec in st.params.items():
        raw = args.get(key)
        if raw is None or raw == "":
            if key not in st.defaults:
                raise ParamError(f"{key} is required")
            out[key] = st.defaults[key]
        elif isinstance(spec, (list, tuple)):
            if raw not in spec:
                raise ParamError(f"{key} must be one of {', '.join(map(str, spec))}")
            out[key] = raw
        elif spec is int:
            try:
                out[key] = int(raw)
            except ValueError:
                raise ParamError(f"{key} must be an integer")
            if out[key] < 0:
                raise ParamError(f"{key} must not be negative")
            if out[key] > MAX_INT_PARAM:
                raise ParamError(f"{key} must be at most {MAX_INT_PARAM}")
        elif spec is bool:
            out[key] = raw.lower() in ("1", "true", "yes")
        else:
            out[key] = raw
    return out


def run(st, conn, args, path_values, today):
    """Answer one request to a stats endpoint. Raises ParamError for bad input."""
    count = args.get("count") or "listens"
    if count not in COUNT_MODES:
        raise ParamError(f"count must be one of {', '.join(COUNT_MODES)}")
    earliest = conn.execute("SELECT MIN(local_date) FROM plays").fetchone()[0]
    earliest = date.fromisoformat(earliest) if earliest else None
    period = resolve_period(args, today, earliest, st.default_period)
    q = Query(conn, period, count if st.counting else "all", today)
    params = parse_params(st, args)
    result = st.func(q, **path_values, **params)
    body = {"period": q.period_json()}
    if st.kind:
        body["kind"] = st.kind
    body.update(q.info)
    body[st.returns] = result
    return body
