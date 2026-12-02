"""Top lists and trends."""
from .core import MINUTES, BarList, Query, stat
from .groups import ALBUM, ARTIST, GROUPS, TRACK

TOP_PARAMS = {"by": ["listens", "minutes"], "limit": int}
TOP_NUMBERS = "listens minutes first_played last_played series"


def top(q: Query, group, by, limit):
    rows = q.rows(
        f"""SELECT {group.key} AS id, COUNT(*) AS listens, {MINUTES} AS minutes,
                   MIN(p.local_date) AS first_played, MAX(p.local_date) AS last_played
            FROM {q.plays} p {group.join}
            WHERE {q.where} AND {group.key} IS NOT NULL
            GROUP BY 1 ORDER BY {by} DESC, listens DESC, id LIMIT ?""",
        min(limit, 500),
    )
    return group.add_series(q, group.attach(q, rows))


def top_view(label, sub):
    return BarList(label=label, sub=sub, value="listens", image="image", spark="series")


@stat(
    "top-tracks",
    title="Top tracks",
    params=TOP_PARAMS,
    fields="id title version artist_names album_id album_title image " + TOP_NUMBERS,
    kind="track",
    view=top_view("title", "artist_names"),
)
def top_tracks(q: Query, by="listens", limit=20):
    """The most played tracks, each with listens per bucket over the period."""
    return top(q, TRACK, by, limit)


@stat(
    "top-artists",
    title="Top artists",
    params=TOP_PARAMS,
    fields="id name image " + TOP_NUMBERS,
    kind="artist",
    view=top_view("name", None),
)
def top_artists(q: Query, by="listens", limit=20):
    """The most played artists. A track with several artists counts for each of them."""
    return top(q, ARTIST, by, limit)


@stat(
    "top-albums",
    title="Top albums",
    params=TOP_PARAMS,
    fields="id title artist_names image release_date " + TOP_NUMBERS,
    kind="album",
    view=top_view("title", "artist_names"),
)
def top_albums(q: Query, by="listens", limit=20):
    """The most played albums."""
    return top(q, ALBUM, by, limit)


@stat(
    "trends",
    title="Trends",
    params={"group": list(GROUPS), "direction": ["rising", "falling"], "limit": int},
    fields="id title name version artist_names album_id album_title image release_date "
           "listens previous_listens change change_pct series",
    view=BarList(label=["title", "name"], sub="artist_names", value="change", image="image",
                 spark="series"),
)
def trends(q: Query, group="artists", direction="rising", limit=10):
    """Items whose listens changed most against the previous period of equal length.

    The series covers both periods. With period=all there is no previous
    period and the list is empty.
    """
    g = GROUPS[group]
    q.info["kind"] = g.kind
    if not q.previous:
        return []
    rows = q.rows(
        f"""SELECT id, listens, previous_listens, listens - previous_listens AS change
            FROM (SELECT {g.key} AS id,
                         SUM({q.where}) AS listens,
                         SUM({q.where_prev}) AS previous_listens
                  FROM {q.plays} p {g.join}
                  WHERE {q.between(q.previous[0], q.end)} AND {g.key} IS NOT NULL
                  GROUP BY 1)
            WHERE change {'>' if direction == 'rising' else '<'} 0
            ORDER BY change {'DESC' if direction == 'rising' else 'ASC'}, listens DESC, id
            LIMIT ?""",
        min(limit, 500),
    )
    for r in rows:
        prev = r["previous_listens"]
        r["change_pct"] = round(100 * r["change"] / prev, 1) if prev else None
    return g.add_series(q, g.attach(q, rows), start=q.previous[0])
