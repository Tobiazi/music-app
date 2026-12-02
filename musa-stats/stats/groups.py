"""Tracks, albums and artists as groups of plays.

A group knows the SQL that gives the item id for a play row `p`, and how to
load each item's metadata (id, a name field and an image). Endpoints that
rank or detail items use these, so every item looks the same everywhere.
"""
import json
from dataclasses import dataclass


@dataclass(frozen=True)
class Group:
    kind: str          # track, album or artist
    key: str           # SQL for the item id of play row p
    join: str          # joins the key needs
    name_field: str    # title or name
    meta_sql: str      # selects metadata; must end in "WHERE <id column>"
    meta_fields: tuple

    def meta(self, q, ids):
        rows = q.rows(f"{self.meta_sql} IN (SELECT value FROM json_each(?))", json.dumps(list(ids)))
        return {r["id"]: r for r in rows}

    def attach(self, q, rows):
        """Put each row's metadata first, so items read id, name, image, numbers."""
        meta = self.meta(q, [r["id"] for r in rows])
        empty = {f: None for f in self.meta_fields}
        out = []
        for r in rows:
            m = meta.get(r["id"]) or {**empty, "id": r["id"], self.name_field: r["id"]}
            out.append({**m, **r})
        return out

    def add_series(self, q, rows, start=None, end=None):
        """Give each row a zero-filled `series` of counted listens per bucket."""
        start, end = start or q.start, end or q.end
        bucket = q.auto_bucket(start, end)
        q.info["series_bucket"] = bucket
        ids = [r["id"] for r in rows]
        found = {}
        for r in q.rows(
            f"""SELECT {self.key} AS id, {q.bucket_sql(bucket)} AS t, COUNT(*) AS listens
                FROM {q.plays} p {self.join}
                WHERE {q.between(start, end)} AND {self.key} IN (SELECT value FROM json_each(?))
                GROUP BY 1, 2""",
            json.dumps(ids),
        ):
            found.setdefault(r["id"], []).append({"t": r["t"], "listens": r["listens"]})
        for r in rows:
            r["series"] = q.fill(found.get(r["id"], []), bucket, {"listens": 0}, start=start, end=end)
        return rows


TRACK = Group(
    kind="track",
    key="p.track_id",
    join="",
    name_field="title",
    meta_sql="""SELECT t.id, COALESCE(t.title, t.id) AS title, t.version, t.artist_names,
                       t.album_id, al.title AS album_title, al.image
                FROM tracks t LEFT JOIN albums al ON al.id = t.album_id WHERE t.id""",
    meta_fields=("id", "title", "version", "artist_names", "album_id", "album_title", "image"),
)
ALBUM = Group(
    kind="album",
    key="pt.album_id",
    join="JOIN tracks pt ON pt.id = p.track_id",
    name_field="title",
    meta_sql="""SELECT al.id, COALESCE(al.title, al.id) AS title, al.artist_names, al.image,
                       al.release_date
                FROM albums al WHERE al.id""",
    meta_fields=("id", "title", "artist_names", "image", "release_date"),
)
ARTIST = Group(
    kind="artist",
    key="pa.artist_id",
    join="JOIN track_artists pa ON pa.track_id = p.track_id",
    name_field="name",
    meta_sql="SELECT ar.id, COALESCE(ar.name, ar.id) AS name, ar.image FROM artists ar WHERE ar.id",
    meta_fields=("id", "name", "image"),
)

GROUPS = {"tracks": TRACK, "albums": ALBUM, "artists": ARTIST}
BY_KIND = {g.kind: g for g in GROUPS.values()}
