"""Summary, timeline, heatmap, streaks, discovery and breakdown."""
from datetime import date, timedelta

from .core import Bar, Donut, Heatmap, Line, Query, Tiles, stat

SUMMARY_FIELDS = ("listens minutes tracks artists albums plays skips skip_rate "
                  "active_days minutes_per_day")


def totals(q: Query, start, end):
    row = q.one(
        f"""SELECT COALESCE(SUM({q.counted}), 0) AS listens,
                   {q.counted_minutes} AS minutes,
                   COUNT(DISTINCT CASE WHEN {q.counted} THEN p.track_id END) AS tracks,
                   COUNT(DISTINCT CASE WHEN {q.counted} THEN pt.album_id END) AS albums,
                   COUNT(*) AS plays,
                   COALESCE(SUM(p.is_skip), 0) AS skips,
                   COUNT(DISTINCT CASE WHEN {q.counted} THEN p.local_date END) AS active_days
            FROM all_plays p LEFT JOIN tracks pt ON pt.id = p.track_id
            WHERE {q.between(start, end)}"""
    )
    artists = q.value(
        f"""SELECT COUNT(DISTINCT pa.artist_id) FROM {q.plays} p
            JOIN track_artists pa ON pa.track_id = p.track_id
            WHERE {q.between(start, end)}"""
    )
    days = (date.fromisoformat(end) - date.fromisoformat(start)).days + 1
    return {
        "listens": row["listens"],
        "minutes": row["minutes"],
        "tracks": row["tracks"],
        "artists": artists,
        "albums": row["albums"],
        "plays": row["plays"],
        "skips": row["skips"],
        "skip_rate": round(row["skips"] / row["plays"], 3) if row["plays"] else None,
        "active_days": row["active_days"],
        "minutes_per_day": round(row["minutes"] / days, 1),
    }


@stat(
    "summary",
    title="Summary",
    fields=SUMMARY_FIELDS + " previous",
    returns="item",
    view=Tiles(fields=["listens", "minutes", "minutes_per_day", "tracks", "artists", "albums",
                       "skip_rate", "active_days"], compare="previous", wide=True),
)
def summary(q: Query):
    """Totals for the period, with the same numbers for the previous period of equal length."""
    item = totals(q, q.start, q.end)
    item["previous"] = totals(q, *q.previous) if q.previous else None
    return item


@stat(
    "timeline",
    title="Listening over time",
    params={"bucket": ["auto", "day", "week", "month"]},
    fields="t listens minutes plays skips",
    view=[Bar(x="t", y="listens", wide=True), Line(x="t", y="minutes", wide=True)],
)
def timeline(q: Query, bucket="auto"):
    """Listens, minutes, plays and skips per day, week or month, zero-filled.

    Weeks start on Monday. The first and last bucket can reach outside the
    period; only plays inside the period count.
    """
    if bucket == "auto":
        bucket = q.auto_bucket()
    q.info["bucket"] = bucket
    rows = q.rows(
        f"""SELECT {q.bucket_sql(bucket)} AS t, COALESCE(SUM({q.counted}), 0) AS listens,
                   {q.counted_minutes} AS minutes, COUNT(*) AS plays,
                   COALESCE(SUM(p.is_skip), 0) AS skips
            FROM all_plays p WHERE {q.where} GROUP BY 1"""
    )
    return q.fill(rows, bucket, {"listens": 0, "minutes": 0.0, "plays": 0, "skips": 0})


@stat(
    "heatmap",
    title="Week and hour",
    fields="weekday hour listens minutes",
    view=Heatmap(x="hour", y="weekday", value="listens", wide=True),
)
def heatmap(q: Query):
    """Listens per weekday and hour in Helsinki time: 168 cells, Monday 00 first."""
    found = {
        (r["weekday"], r["hour"]): r
        for r in q.rows(
            f"""SELECT p.local_weekday AS weekday, p.local_hour AS hour, COUNT(*) AS listens,
                       ROUND(COALESCE(SUM(p.ms_played), 0) / 60000.0, 1) AS minutes
                FROM {q.plays} p WHERE {q.where} GROUP BY 1, 2"""
        )
    }
    return [found.get((d, h), {"weekday": d, "hour": h, "listens": 0, "minutes": 0.0})
            for d in range(1, 8) for h in range(24)]


def runs(days):
    """Consecutive-day runs in a sorted list of dates, as (start, end) pairs."""
    out = []
    for d in days:
        if out and d - out[-1][1] == timedelta(days=1):
            out[-1][1] = d
        else:
            out.append([d, d])
    return out


@stat(
    "streaks",
    title="Streaks",
    fields="current_days current_start longest_days longest_start longest_end active_days days",
    returns="item",
    view=Tiles(fields=["current_days", "longest_days", "active_days"]),
)
def streaks(q: Query):
    """The current daily listening streak and the longest one in the period.

    The current streak ends today, or yesterday when nothing has played today
    yet, and ignores the period.
    """
    all_days = [date.fromisoformat(r["d"]) for r in q.rows(
        f"SELECT DISTINCT p.local_date AS d FROM {q.plays} p ORDER BY 1")]
    # Plays dated after today come from a phone clock set ahead.
    past = [d for d in all_days if d <= q.today]
    current = next((r for r in runs(past) if r[1] >= q.today - timedelta(days=1)), None)
    in_period = [d for d in all_days if q.period.start <= d <= q.period.end]
    longest = max(runs(in_period), key=lambda r: ((r[1] - r[0]).days, r[1]), default=None)
    return {
        "current_days": (current[1] - current[0]).days + 1 if current else 0,
        "current_start": current[0].isoformat() if current else None,
        "longest_days": (longest[1] - longest[0]).days + 1 if longest else 0,
        "longest_start": longest[0].isoformat() if longest else None,
        "longest_end": longest[1].isoformat() if longest else None,
        "active_days": len(in_period),
        "days": q.period.days,
    }


@stat(
    "discovery",
    title="New music",
    params={"bucket": ["auto", "day", "week", "month"]},
    fields="t new_tracks new_artists new_albums",
    view=Bar(x="t", y="new_tracks"),
)
def discovery(q: Query, bucket="auto"):
    """Tracks, artists and albums heard for the first time ever, per bucket."""
    if bucket == "auto":
        bucket = q.auto_bucket()
    q.info["bucket"] = bucket
    out = {}
    for name, key, join in (
        ("new_tracks", "p.track_id", ""),
        ("new_artists", "pa.artist_id", "JOIN track_artists pa ON pa.track_id = p.track_id"),
        ("new_albums", "pt.album_id", "JOIN tracks pt ON pt.id = p.track_id"),
    ):
        for r in q.rows(
            f"""WITH firsts AS (
                    SELECT {key} AS id, MIN(p.local_date) AS d FROM {q.plays} p {join}
                    WHERE {key} IS NOT NULL GROUP BY 1)
                SELECT {q.bucket_sql(bucket, 'd')} AS t, COUNT(*) AS n
                FROM firsts WHERE {q.between(q.start, q.end, 'd')} GROUP BY 1"""
        ):
            out.setdefault(r["t"], {"t": r["t"]})[name] = r["n"]
    return q.fill(list(out.values()), bucket, {"new_tracks": 0, "new_artists": 0, "new_albums": 0})


BREAKDOWN_FIELDS = ["quality", "source", "output_route", "network", "context_type", "device",
                    "end_reason", "repeat_mode"]


@stat(
    "breakdown",
    title="Breakdown",
    params={"by": BREAKDOWN_FIELDS},
    fields="value listens minutes share",
    view=Donut(label="value", value="listens"),
)
def breakdown(q: Query, by="quality"):
    """Listens and minutes per value of one play field, such as quality or output route."""
    rows = q.rows(
        f"""SELECT COALESCE(CAST(p.{by} AS TEXT), 'unknown') AS value, COUNT(*) AS listens,
                   ROUND(COALESCE(SUM(p.ms_played), 0) / 60000.0, 1) AS minutes
            FROM {q.plays} p WHERE {q.where} GROUP BY 1 ORDER BY 2 DESC, 1"""
    )
    total = sum(r["listens"] for r in rows)
    for r in rows:
        r["share"] = round(r["listens"] / total, 3)
    return rows
