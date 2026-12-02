"""Detail and play dates of one track, album or artist.

These endpoints default to period=all, so first_played and last_played are
the first and last listen ever unless the request names a period.
"""
from flask import abort

from .core import MINUTES, BarList, Calendar, Line, Query, Tiles, stat
from .groups import BY_KIND, TRACK

DETAIL_FIELDS = ("id title name version artist_names album_id album_title image release_date "
                 "listens minutes plays skips skip_rate first_played last_played active_days "
                 "timeline top_tracks")


def load_meta(q: Query, group, item_id):
    meta = group.meta(q, [item_id]).get(item_id)
    if meta is None:
        abort(404, description=f"no {group.kind} with id {item_id}")
    return meta


def make_detail(group):
    def detail(q: Query, id):
        item = load_meta(q, group, id)
        where = f"{q.where} AND {group.key} = ?"
        totals = q.one(
            f"""SELECT COALESCE(SUM({q.counted}), 0) AS listens, {q.counted_minutes} AS minutes,
                       COUNT(*) AS plays, COALESCE(SUM(p.is_skip), 0) AS skips,
                       MIN(CASE WHEN {q.counted} THEN p.local_date END) AS first_played,
                       MAX(CASE WHEN {q.counted} THEN p.local_date END) AS last_played,
                       COUNT(DISTINCT CASE WHEN {q.counted} THEN p.local_date END) AS active_days
                FROM all_plays p {group.join} WHERE {where}""",
            id,
        )
        item.update(totals)
        item["skip_rate"] = round(totals["skips"] / totals["plays"], 3) if totals["plays"] else None
        bucket = q.auto_bucket()
        q.info["bucket"] = bucket
        item["timeline"] = q.fill(
            q.rows(
                f"""SELECT {q.bucket_sql(bucket)} AS t, COALESCE(SUM({q.counted}), 0) AS listens,
                           {q.counted_minutes} AS minutes, COALESCE(SUM(p.is_skip), 0) AS skips
                    FROM all_plays p {group.join} WHERE {where} GROUP BY 1""",
                id,
            ),
            bucket, {"listens": 0, "minutes": 0.0, "skips": 0},
        )
        if group is not TRACK:
            tracks = q.rows(
                f"""SELECT p.track_id AS id, COUNT(*) AS listens, {MINUTES} AS minutes
                    FROM {q.plays} p {group.join} WHERE {where}
                    GROUP BY 1 ORDER BY listens DESC, minutes DESC, id LIMIT 10""",
                id,
            )
            item["top_tracks"] = [{"id": t["id"], "title": t["title"], "listens": t["listens"],
                                   "minutes": t["minutes"]} for t in TRACK.attach(q, tracks)]
        return item

    detail.__doc__ = (f"Totals, first and last listen, skip rate and a zero-filled timeline "
                      f"for one {group.kind}.")
    return detail


def make_dates(group):
    def dates(q: Query, id):
        load_meta(q, group, id)
        return q.rows(
            f"""SELECT p.local_date AS date, COUNT(*) AS listens, {MINUTES} AS minutes
                FROM {q.plays} p {group.join}
                WHERE {q.where} AND {group.key} = ?
                GROUP BY 1 ORDER BY 1""",
            id,
        )

    dates.__doc__ = f"Every date the {group.kind} was played, with listens and minutes on each date."
    return dates


for kind, group in BY_KIND.items():
    stat(
        f"{kind}/<id>",
        title=f"{kind.capitalize()} detail",
        fields=DETAIL_FIELDS,
        returns="item",
        kind=kind,
        default_period="all",
        view=[Tiles(fields=["listens", "minutes", "skip_rate", "first_played", "last_played"]),
              Line(x="t", y="listens", field="timeline"),
              *([] if group is TRACK else
                [BarList(field="top_tracks", label="title", value="listens", kind="track")])],
    )(make_detail(group))
    stat(
        f"{kind}/<id>/dates",
        title=f"{kind.capitalize()} play dates",
        fields="date listens minutes",
        kind=kind,
        default_period="all",
        view=Calendar(date="date", value="listens"),
    )(make_dates(group))
