"""When and how you listen: hours, weekdays, sessions, new against familiar
music and the tracks you played most in one day."""
from collections import defaultdict
from datetime import datetime

from db import TZ

from .core import Bar, BarList, Line, Query, bucket_start, stat
from .groups import TRACK
from .taste import BUCKET_CHOICES, bucket_for

# A pause longer than this between two plays starts a new session.
SESSION_GAP_S = 20 * 60


def by_clock(q: Query, column, values):
    found = {r["k"]: r for r in q.rows(
        f"""SELECT p.{column} AS k, COUNT(*) AS listens,
                   ROUND(COALESCE(SUM(p.ms_played), 0) / 60000.0, 1) AS minutes
            FROM {q.plays} p WHERE {q.where} GROUP BY 1""")}
    total = sum(r["listens"] for r in found.values())
    return [{"listens": found[v]["listens"] if v in found else 0,
             "minutes": found[v]["minutes"] if v in found else 0.0,
             "share": round(found[v]["listens"] / total, 3) if v in found and total else 0.0,
             "_k": v} for v in values]


@stat(
    "hours",
    title="Hours of the day",
    fields="hour listens minutes share",
    view=Bar(x="hour", y="listens"),
)
def hours(q: Query):
    """Listens per hour of the day in Helsinki time, 0 to 23."""
    return [{"hour": r.pop("_k"), **r} for r in by_clock(q, "local_hour", range(24))]


@stat(
    "weekdays",
    title="Days of the week",
    fields="weekday listens minutes share",
    view=Bar(x="weekday", y="listens"),
)
def weekdays(q: Query):
    """Listens per day of the week. 1 is Monday."""
    return [{"weekday": r.pop("_k"), **r} for r in by_clock(q, "local_weekday", range(1, 8))]


@stat(
    "sessions",
    title="Listening sessions",
    params={"bucket": BUCKET_CHOICES},
    fields="t sessions minutes average_minutes",
    view=[Bar(x="t", y="sessions"), Line(x="t", y="average_minutes")],
)
def sessions(q: Query, bucket="auto"):
    """Listening sessions per bucket. A session is a run of plays with less than
    20 minutes between one play's end and the next one's start.

    The response also has `total`, `average_minutes`, `longest_minutes` and
    `longest_date` for the whole period. Minutes count the counted plays.
    """
    bucket = bucket_for(q, bucket)
    q.info["bucket"] = bucket
    plays = q.rows(
        f"""SELECT p.started_at,
                   COALESCE(p.ended_at, p.started_at + (COALESCE(p.ms_played, 0)
                            + COALESCE(p.paused_ms, 0)) / 1000.0) AS ended_at,
                   p.ms_played
            FROM {q.plays} p WHERE {q.where} ORDER BY p.started_at"""
    )
    found = []  # [start, end, ms]
    for p in plays:
        if found and p["started_at"] - found[-1][1] <= SESSION_GAP_S:
            found[-1][1] = max(found[-1][1], p["ended_at"])
            found[-1][2] += p["ms_played"] or 0
        else:
            found.append([p["started_at"], p["ended_at"], p["ms_played"] or 0])
    per_bucket = defaultdict(lambda: {"sessions": 0, "minutes": 0.0})
    for start, _, ms in found:
        t = bucket_start(datetime.fromtimestamp(start, TZ).date(), bucket).isoformat()
        per_bucket[t]["sessions"] += 1
        per_bucket[t]["minutes"] += ms / 60000
    longest = max(found, key=lambda s: s[2], default=None)
    q.info["total"] = len(found)
    q.info["average_minutes"] = round(sum(s[2] for s in found) / 60000 / len(found), 1) if found else None
    q.info["longest_minutes"] = round(longest[2] / 60000, 1) if longest else None
    q.info["longest_date"] = datetime.fromtimestamp(longest[0], TZ).date().isoformat() if longest else None
    rows = [{"t": t, "sessions": v["sessions"], "minutes": round(v["minutes"], 1),
             "average_minutes": round(v["minutes"] / v["sessions"], 1)} for t, v in per_bucket.items()]
    return q.fill(rows, bucket, {"sessions": 0, "minutes": 0.0, "average_minutes": 0.0})


@stat(
    "familiarity",
    title="New and familiar",
    params={"bucket": BUCKET_CHOICES},
    fields="t new_listens familiar_listens new_share",
    view=Line(x="t", y="new_share", wide=True),
)
def familiarity(q: Query, bucket="auto"):
    """Listens per bucket to tracks first heard in that bucket, against tracks
    heard before it."""
    bucket = bucket_for(q, bucket)
    q.info["bucket"] = bucket
    rows = q.rows(
        f"""WITH firsts AS (SELECT p.track_id, MIN(p.local_date) AS d FROM {q.plays} p GROUP BY 1)
            SELECT {q.bucket_sql(bucket)} AS t,
                   SUM({q.bucket_sql(bucket, 'f.d')} = {q.bucket_sql(bucket)}) AS new_listens,
                   SUM({q.bucket_sql(bucket, 'f.d')} != {q.bucket_sql(bucket)}) AS familiar_listens
            FROM {q.plays} p JOIN firsts f ON f.track_id = p.track_id
            WHERE {q.where} GROUP BY 1"""
    )
    for r in rows:
        total = r["new_listens"] + r["familiar_listens"]
        r["new_share"] = round(r["new_listens"] / total, 3) if total else None
    return q.fill(rows, bucket, {"new_listens": 0, "familiar_listens": 0, "new_share": None})


@stat(
    "on-repeat",
    title="On repeat",
    params={"limit": int},
    fields="id title version artist_names album_id album_title image date listens",
    kind="track",
    view=BarList(label="title", sub="artist_names", value="listens", image="image"),
)
def on_repeat(q: Query, limit=10):
    """The tracks you played most times in a single day, with that day. Each
    track appears once, on its busiest day."""
    rows = q.rows(
        f"""SELECT id, date, listens FROM (
                SELECT p.track_id AS id, p.local_date AS date, COUNT(*) AS listens,
                       ROW_NUMBER() OVER (PARTITION BY p.track_id
                                          ORDER BY COUNT(*) DESC, p.local_date DESC) AS n
                FROM {q.plays} p WHERE {q.where} GROUP BY 1, 2)
            WHERE n = 1 AND listens > 1
            ORDER BY listens DESC, date DESC, id LIMIT ?""",
        min(limit, 500),
    )
    return TRACK.attach(q, rows)
