"""Skip stats. These read all plays, because a skip never counts as a listen,
so they ignore count=all."""
from .core import BarList, Histogram, Query, stat
from .groups import GROUPS


@stat(
    "skips",
    title="Most skipped",
    params={"group": list(GROUPS), "min_plays": int, "limit": int},
    fields="id title name version artist_names album_id album_title image release_date "
           "plays skips listens skip_rate",
    counting=False,
    view=BarList(label=["title", "name"], sub="artist_names", value="skip_rate", image="image",
                 format="pct"),
)
def skips(q: Query, group="tracks", min_plays=3, limit=20):
    """Items with the highest skip rate, among items with at least min_plays plays."""
    g = GROUPS[group]
    q.info["kind"] = g.kind
    rows = q.rows(
        f"""SELECT {g.key} AS id, COUNT(*) AS plays, SUM(p.is_skip) AS skips,
                   SUM(p.is_listen) AS listens,
                   ROUND(1.0 * SUM(p.is_skip) / COUNT(*), 3) AS skip_rate
            FROM all_plays p {g.join}
            WHERE {q.where} AND {g.key} IS NOT NULL
            GROUP BY 1 HAVING plays >= ? AND skips > 0
            ORDER BY skip_rate DESC, skips DESC, id LIMIT ?""",
        max(min_plays, 1), min(limit, 500),
    )
    return g.attach(q, rows)


@stat(
    "skip-positions",
    title="Where skips happen",
    fields="from_pct to_pct skips share",
    counting=False,
    view=Histogram(x="from_pct", x2="to_pct", value="skips"),
)
def skip_positions(q: Query):
    """How far into a track skips happen, in 10 % buckets of the track length.

    The position is start_position_ms plus ms_played. Plays without a known
    duration are left out.
    """
    found = dict(tuple(r) for r in q.conn.execute(
        f"""SELECT MIN(9, MAX(0, CAST(10.0 * (COALESCE(p.start_position_ms, 0) + p.ms_played)
                                      / p.duration_ms AS INTEGER))) AS b, COUNT(*)
            FROM all_plays p
            WHERE {q.where} AND p.is_skip AND p.duration_ms > 0 AND p.ms_played IS NOT NULL
            GROUP BY 1"""
    ).fetchall())
    total = sum(found.values())
    return [{"from_pct": b * 10, "to_pct": b * 10 + 10, "skips": found.get(b, 0),
             "share": round(found.get(b, 0) / total, 3) if total else 0.0}
            for b in range(10)]
