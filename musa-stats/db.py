"""Schema, connections and play ingest.

The ingest format is documented in API.md. Times are Unix seconds. The server
computes each play's date, hour and weekday in Europe/Helsinki time once, at
ingest, so stats queries never need time zone math.
"""
import json
import math
import re
import sqlite3
import time
from datetime import datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

TZ_NAME = "Europe/Helsinki"
TZ = ZoneInfo(TZ_NAME)
MAX_BATCH = 1000

# Counting rules. A play counts as a listen when it played at least 30 s, and
# at least half the track or 4 minutes. Without a known duration only the
# 30 s limit applies. A skip is a play that ended with skipped_next or
# skipped_prev before it counted as a listen.
LISTEN_MIN_MS = 30_000
LISTEN_ALWAYS_MS = 240_000
SKIP_REASONS = ("skipped_next", "skipped_prev")

# Play fields stored in their own columns, with the type a client must send.
# Anything else a client sends goes into `extra`, so clients can log new
# things without a server change.
PLAY_FIELDS = {
    "started_at": float,         # Unix seconds, when playback of this track began
    "ended_at": float,           # Unix seconds, when it stopped for any reason
    "ms_played": int,            # audio actually played, without pauses
    "duration_ms": int,          # track length
    "track_id": str,             # Tidal track id
    "isrc": str,
    "end_reason": str,           # finished, skipped_next, skipped_prev, stopped, error, ...
    "source": str,               # client: ios, linux-cli, ...
    "device": str,               # device name
    "quality": str,              # LOW, HIGH, LOSSLESS, HI_RES_LOSSLESS
    "start_position_ms": int,    # where in the track playback started
    "paused_ms": int,            # time spent paused during this play
    "shuffle": bool,
    "repeat_mode": str,          # off, all, one
    "output_route": str,         # speaker, AirPods name, Bluetooth device, CarPlay
    "network": str,              # wifi, cellular, offline
    "reported_to_tidal": bool,
}
PLAY_JSON_FIELDS = ("context", "events")  # objects and lists, stored as JSON text

SQL_TYPES = {float: "REAL", int: "INTEGER", bool: "INTEGER", str: "TEXT"}

SCHEMA = f"""
CREATE TABLE IF NOT EXISTS plays (
    id TEXT PRIMARY KEY,
    {", ".join(f"{name} {SQL_TYPES[t]}" for name, t in PLAY_FIELDS.items())},
    {", ".join(f"{name} TEXT" for name in PLAY_JSON_FIELDS)},
    extra TEXT,
    local_date TEXT NOT NULL,
    local_hour INTEGER NOT NULL,
    local_weekday INTEGER NOT NULL,
    received_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS plays_started_at ON plays(started_at);
-- These hold every column that most stats read, so SQLite doesn't look up
-- each play's row. They begin with the same columns as the two before them.
CREATE INDEX IF NOT EXISTS plays_cover ON plays(
    local_date, track_id, ms_played, duration_ms, end_reason, local_hour, local_weekday);
CREATE INDEX IF NOT EXISTS plays_firsts ON plays(track_id, local_date, ms_played, duration_ms);
DROP INDEX IF EXISTS plays_date_track;
DROP INDEX IF EXISTS plays_track_date;

CREATE TABLE IF NOT EXISTS tracks (
    id TEXT PRIMARY KEY,
    title TEXT,
    version TEXT,
    isrc TEXT,
    duration_ms INTEGER,
    explicit INTEGER,
    bpm REAL,
    key TEXT,
    key_scale TEXT,
    popularity REAL,
    album_id TEXT,
    track_number INTEGER,
    volume_number INTEGER,
    artist_names TEXT,
    raw TEXT,
    updated_at REAL
);
CREATE INDEX IF NOT EXISTS tracks_album ON tracks(album_id);
CREATE INDEX IF NOT EXISTS tracks_cover ON tracks(id, album_id, bpm, key, key_scale, popularity);

CREATE TABLE IF NOT EXISTS albums (
    id TEXT PRIMARY KEY,
    title TEXT,
    release_date TEXT,
    barcode_id TEXT,
    image TEXT,
    explicit INTEGER,
    number_of_items INTEGER,
    duration_ms INTEGER,
    album_type TEXT,
    popularity REAL,
    artist_names TEXT,
    raw TEXT,
    updated_at REAL
);

CREATE TABLE IF NOT EXISTS artists (
    id TEXT PRIMARY KEY,
    name TEXT,
    image TEXT,
    popularity REAL,
    raw TEXT,
    updated_at REAL
);

CREATE TABLE IF NOT EXISTS track_artists (
    track_id TEXT NOT NULL,
    artist_id TEXT NOT NULL,
    position INTEGER NOT NULL,
    PRIMARY KEY (track_id, artist_id)
);
CREATE INDEX IF NOT EXISTS track_artists_artist ON track_artists(artist_id);

-- Genres and moods (Tidal's toneTags) of a track, lower case. The client
-- looks them up after the play, see POST /api/tracks.
CREATE TABLE IF NOT EXISTS track_genres (
    track_id TEXT NOT NULL,
    genre TEXT NOT NULL,
    position INTEGER NOT NULL,
    PRIMARY KEY (track_id, genre)
);
CREATE INDEX IF NOT EXISTS track_genres_genre ON track_genres(genre);

CREATE TABLE IF NOT EXISTS track_moods (
    track_id TEXT NOT NULL,
    mood TEXT NOT NULL,
    PRIMARY KEY (track_id, mood)
);

-- Every play with the counting rules applied. Stats read from these two
-- views, never from `plays`, so no endpoint applies the rules differently.
DROP VIEW IF EXISTS listens;
DROP VIEW IF EXISTS all_plays;
CREATE VIEW all_plays AS
SELECT q.*,
       q.is_listen = 0 AND q.end_reason IN {SKIP_REASONS!r} AS is_skip
FROM (
    SELECT p.*,
           COALESCE(p.ms_played, 0) >= {LISTEN_MIN_MS}
           AND (p.ms_played >= {LISTEN_ALWAYS_MS}
                OR p.duration_ms IS NULL OR p.duration_ms <= 0
                OR p.ms_played * 2 >= p.duration_ms) AS is_listen,
           json_extract(p.context, '$.type') AS context_type
    FROM plays p
) q;
CREATE VIEW listens AS SELECT * FROM all_plays WHERE is_listen;
"""

PLAY_COLUMNS = [
    "id", *PLAY_FIELDS, *PLAY_JSON_FIELDS, "extra",
    "local_date", "local_hour", "local_weekday", "received_at",
]
UPSERT_PLAY = (
    f"INSERT INTO plays ({', '.join(PLAY_COLUMNS)}) "
    f"VALUES ({', '.join('?' * len(PLAY_COLUMNS))}) "
    f"ON CONFLICT(id) DO UPDATE SET {', '.join(f'{c}=excluded.{c}' for c in PLAY_COLUMNS[1:])}"
)


def connect(path):
    conn = sqlite3.connect(path, timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA busy_timeout=10000")
    return conn


# Columns added after the first release. init_db adds them to an older database.
ADDED_COLUMNS = {
    "tracks": {
        "details_at": "REAL",        # when the track's looked-up details last arrived
        "details_status": "TEXT",    # complete, no_genres or not_found, as the client found it on Tidal
    },
}


def init_db(path):
    conn = connect(path)
    try:
        conn.execute("PRAGMA journal_mode=WAL")
        conn.executescript(SCHEMA)
        for table, added in ADDED_COLUMNS.items():
            present = {r["name"] for r in conn.execute(f"PRAGMA table_info({table})")}
            for name, sql_type in added.items():
                if name not in present:
                    conn.execute(f"ALTER TABLE {table} ADD COLUMN {name} {sql_type}")
        # After the loop above, since an older database gets details_at there.
        conn.execute("CREATE INDEX IF NOT EXISTS tracks_missing ON tracks(id) WHERE details_at IS NULL")
        conn.commit()
    finally:
        conn.close()


def local_today(now=None):
    """Today's date in Helsinki. `now` is an aware datetime, for tests."""
    return (now or datetime.now(TZ)).astimezone(TZ).date()


def local_parts(unix_seconds):
    """Date, hour and ISO weekday (1 is Monday) of a moment in Helsinki time."""
    t = datetime.fromtimestamp(unix_seconds, TZ)
    return t.date().isoformat(), t.hour, t.isoweekday()


# Metadata snapshots use Tidal's v2 attribute names. Each entry maps a
# snapshot key to (column, type). Unknown keys stay only in `raw`.
TRACK_FIELDS = {
    "title": ("title", str),
    "version": ("version", str),
    "isrc": ("isrc", str),
    "explicit": ("explicit", bool),
    "bpm": ("bpm", float),
    "key": ("key", str),
    "keyScale": ("key_scale", str),
    "popularity": ("popularity", float),
    "trackNumber": ("track_number", int),
    "volumeNumber": ("volume_number", int),
    "detailsStatus": ("details_status", str),
}
ALBUM_FIELDS = {
    "title": ("title", str),
    "releaseDate": ("release_date", str),
    "barcodeId": ("barcode_id", str),
    "image": ("image", str),
    "explicit": ("explicit", bool),
    "numberOfItems": ("number_of_items", int),
    "type": ("album_type", str),
    "popularity": ("popularity", float),
}
ARTIST_FIELDS = {
    "name": ("name", str),
    "image": ("image", str),
    "popularity": ("popularity", float),
}

ISO_DURATION = re.compile(
    r"^P(?:(?P<d>\d+(?:\.\d+)?)D)?"
    r"(?:T(?:(?P<h>\d+(?:\.\d+)?)H)?(?:(?P<m>\d+(?:\.\d+)?)M)?(?:(?P<s>\d+(?:\.\d+)?)S)?)?$"
)


def parse_duration_ms(value):
    """Milliseconds from an ISO 8601 duration such as PT4M8S."""
    match = ISO_DURATION.match(value) if isinstance(value, str) else None
    if not match or value in ("P", "PT"):
        raise ValueError(f"duration {value!r} is not an ISO 8601 duration")
    parts = {k: float(v) for k, v in match.groupdict().items() if v}
    seconds = (parts.get("d", 0) * 86400 + parts.get("h", 0) * 3600
               + parts.get("m", 0) * 60 + parts.get("s", 0))
    return round(seconds * 1000)


# Far below 2**63, so SUM over many plays can't overflow in SQLite.
MAX_INT = 10**12
MAX_JSON_DEPTH = 100  # SQLite refuses JSON deeper than 1000


def check_depth(value, what):
    level, depth = [value], 0
    while level:
        depth += 1
        if depth > MAX_JSON_DEPTH:
            raise ValueError(f"{what} is nested too deeply")
        level = [x for v in level if isinstance(v, (list, dict)) for x in (v.values() if isinstance(v, dict) else v)]


def cast(value, kind, what):
    if value is None:
        return None
    if kind is bool:
        if not isinstance(value, (bool, int)):
            raise ValueError(f"{what} must be true or false")
        return int(bool(value))
    if kind is str and not isinstance(value, (str, int)):
        raise ValueError(f"{what} must be a string")
    if kind in (int, float) and (isinstance(value, bool) or not isinstance(value, (int, float))):
        raise ValueError(f"{what} must be a number")
    if kind in (int, float) and not math.isfinite(value):
        raise ValueError(f"{what} must be a finite number")
    if kind is int and abs(value) > MAX_INT:
        raise ValueError(f"{what} is too large")
    if kind is str:
        str(value).encode()  # a lone surrogate can't be stored
    return kind(value)


def entity_id(obj, what):
    if not isinstance(obj, dict):
        raise ValueError(f"{what} must be an object")
    value = obj.get("id")
    if not isinstance(value, (str, int)) or isinstance(value, bool) or str(value) == "":
        raise ValueError(f"{what}.id is required")
    return str(value)


def columns(obj, fields, what):
    return {col: cast(obj.get(key), kind, f"{what}.{key}") for key, (col, kind) in fields.items()}


def parse_play_named(play, received_at):
    """parse_play, with every error naming the play: the client drops only
    the play a 400 names and keeps sending the rest."""
    play_id = play.get("id") if isinstance(play, dict) else None
    try:
        return parse_play(play, received_at)
    except (ValueError, TypeError, AttributeError, OverflowError, OSError) as e:
        message = str(e) or type(e).__name__
        if isinstance(play_id, str) and play_id and play_id not in message:
            message = f"play {play_id}: {message}"
        raise ValueError(message) from e


def parse_play(play, received_at):
    """Turn one ingested play into a plays row and its metadata snapshot."""
    if not isinstance(play, dict):
        raise ValueError("each play must be an object")
    play = dict(play)
    play_id = play.pop("id", None)
    if not isinstance(play_id, str) or not 8 <= len(play_id) <= 64:
        raise ValueError("play.id must be a client-generated id string of 8 to 64 characters, such as a UUID")
    started_at = play.get("started_at")
    if isinstance(started_at, bool) or not isinstance(started_at, (int, float)):
        raise ValueError(f"play {play_id}: started_at (Unix seconds) is required")

    track = play.pop("track", None)
    if track is not None:
        snapshot_id = entity_id(track, f"play {play_id}: track")
        if play.get("track_id") is None:
            play["track_id"] = snapshot_id
        elif str(play["track_id"]) != snapshot_id:
            raise ValueError(f"play {play_id}: track.id differs from track_id")
    if play.get("track_id") in (None, ""):
        raise ValueError(f"play {play_id}: track_id is required")

    values = {}
    for name, kind in PLAY_FIELDS.items():
        values[name] = cast(play.pop(name, None), kind, f"play {play_id}: {name}")
    for name in PLAY_JSON_FIELDS:
        value = play.pop(name, None)
        check_depth(value, f"play {play_id}: {name}")
        values[name] = None if value is None else json.dumps(value, ensure_ascii=False, allow_nan=False)
    snapshot = parse_track(track, f"play {play_id}: track") if track is not None else None
    if values["duration_ms"] is None and snapshot and snapshot["track"]["duration_ms"]:
        values["duration_ms"] = snapshot["track"]["duration_ms"]
    if values["isrc"] is None and snapshot:
        values["isrc"] = snapshot["track"]["isrc"]

    local_date, local_hour, local_weekday = local_parts(values["started_at"])
    row = [play_id, *values.values(),
           json.dumps(play, ensure_ascii=False) if play else None,
           local_date, local_hour, local_weekday, received_at]
    return row, snapshot


def parse_track(track, what):
    track_id = entity_id(track, what)
    track = dict(track)
    album = track.pop("album", None)
    artists = track.pop("artists", None)
    genres = tag_list(track.pop("genres", None), f"{what}.genres")
    moods = tag_list(track.pop("toneTags", None), f"{what}.toneTags")
    cols = columns(track, TRACK_FIELDS, what)
    cols["id"] = track_id
    if track.get("duration_ms") is not None:
        cols["duration_ms"] = cast(track["duration_ms"], int, f"{what}.duration_ms")
    elif track.get("duration") is not None:
        cols["duration_ms"] = parse_duration_ms(track["duration"])
    else:
        cols["duration_ms"] = None
    cols["album_id"] = None if track.get("album_id") is None else str(track["album_id"])

    album_row = None
    if album is not None:
        entity_id(album, f"{what}.album")
        album = dict(album)
        album_artists = album.pop("artists", None)
        album_row = columns(album, ALBUM_FIELDS, f"{what}.album")
        album_row["id"] = entity_id(album, f"{what}.album")
        album_row["duration_ms"] = (parse_duration_ms(album["duration"])
                                    if album.get("duration") is not None else None)
        album_row["artist_names"] = None
        if album_artists is not None:
            album_row["artist_names"] = json.dumps(
                [a.get("name") for a in parse_artists(album_artists, f"{what}.album.artists")],
                ensure_ascii=False)
        album_row["raw"] = json.dumps(album, ensure_ascii=False)
        cols["album_id"] = album_row["id"]

    artist_rows = parse_artists(artists, f"{what}.artists") if artists is not None else None
    cols["artist_names"] = (json.dumps([a["name"] for a in artist_rows], ensure_ascii=False)
                            if artist_rows is not None else None)
    cols["raw"] = json.dumps(track, ensure_ascii=False)
    return {"track": cols, "album": album_row, "artists": artist_rows, "genres": genres, "moods": moods}


def tag_list(value, what):
    """Genre or mood names, lower case and without repeats, or None when not sent.

    Accepts strings or objects with a `name` or `genreName`, as Tidal returns them.
    """
    if value is None:
        return None
    if not isinstance(value, list):
        raise ValueError(f"{what} must be a list")
    out = []
    for item in value:
        name = item.get("genreName") or item.get("name") if isinstance(item, dict) else item
        if not isinstance(name, str):
            raise ValueError(f"{what} must hold names")
        name = " ".join(name.split()).lower()
        if name and name not in out:
            out.append(name)
    return out


def parse_artists(artists, what):
    if not isinstance(artists, list):
        raise ValueError(f"{what} must be a list")
    rows = []
    for i, artist in enumerate(artists):
        artist_id = entity_id(artist, f"{what}[{i}]")
        row = {**columns(artist, ARTIST_FIELDS, f"{what}[{i}]"), "id": artist_id}
        row["raw"] = json.dumps(artist, ensure_ascii=False)
        rows.append(row)
    return rows


def upsert(conn, table, row, now):
    """Insert or update one metadata row. A missing value keeps the stored one.

    The raw JSON is merged into the stored one, so a smaller snapshot, such as
    the details sent after a play, doesn't erase fields like mediaTags.
    """
    row = {**row, "updated_at": now}
    cols = list(row)

    def update(c):
        if c == "raw":
            return ("raw=CASE WHEN json_valid(raw) AND json_valid(excluded.raw) "
                    "THEN json_patch(raw, excluded.raw) ELSE COALESCE(excluded.raw, raw) END")
        return f"{c}=COALESCE(excluded.{c}, {c})"

    conn.execute(
        f"INSERT INTO {table} ({', '.join(cols)}) VALUES ({', '.join('?' * len(cols))}) "
        f"ON CONFLICT(id) DO UPDATE SET " + ", ".join(update(c) for c in cols if c != "id"),
        [row[c] for c in cols],
    )


def store_snapshot(conn, snapshot, now):
    track = snapshot["track"]
    if track.get("details_status") == "not_found":
        # Tidal sometimes leaves a track out of one answer. Details found
        # before stay, or every past listen would drop out of the genre stats.
        known = conn.execute("SELECT details_status FROM tracks WHERE id = ? AND details_at IS NOT NULL",
                             (track["id"],)).fetchone()
        if known and known[0] in ("complete", "no_genres"):
            track = {**track, "details_status": None}
            snapshot = {**snapshot, "track": track, "genres": None, "moods": None}
    if snapshot["album"]:
        album = snapshot["album"]
        upsert(conn, "albums", album, now)
        # Without album artists in the snapshot, the album takes the artists
        # of the first track seen from it.
        conn.execute("UPDATE albums SET artist_names = ? WHERE id = ? AND artist_names IS NULL",
                     (track["artist_names"], album["id"]))
    upsert(conn, "tracks", track, now)
    if snapshot.get("genres") is not None:
        conn.execute("DELETE FROM track_genres WHERE track_id = ?", (track["id"],))
        conn.executemany("INSERT INTO track_genres (track_id, genre, position) VALUES (?, ?, ?)",
                         [(track["id"], g, i) for i, g in enumerate(snapshot["genres"])])
    if snapshot.get("moods") is not None:
        conn.execute("DELETE FROM track_moods WHERE track_id = ?", (track["id"],))
        conn.executemany("INSERT INTO track_moods (track_id, mood) VALUES (?, ?)",
                         [(track["id"], m) for m in snapshot["moods"]])
    if snapshot["artists"] is not None:
        conn.execute("DELETE FROM track_artists WHERE track_id = ?", (track["id"],))
        for position, artist in enumerate(snapshot["artists"]):
            upsert(conn, "artists", artist, now)
            conn.execute(
                "INSERT OR REPLACE INTO track_artists (track_id, artist_id, position) VALUES (?, ?, ?)",
                (track["id"], artist["id"], position),
            )


def ingest(conn, plays, now=None):
    """Store a batch of plays and their metadata. Returns the stored ids.

    Raises ValueError for a malformed batch, before anything is written.
    """
    if not isinstance(plays, list):
        raise ValueError('body must be {"plays": [...]}')
    if len(plays) > MAX_BATCH:
        raise ValueError(f"at most {MAX_BATCH} plays per request")
    now = time.time() if now is None else now
    parsed = [parse_play_named(p, now) for p in plays]
    with conn:
        for row, snapshot in parsed:
            conn.execute(UPSERT_PLAY, row)
            if snapshot:
                store_snapshot(conn, snapshot, now)
                # A snapshot with genres carries the looked-up details, so
                # the track needs no separate POST /api/tracks.
                if snapshot["genres"] is not None:
                    conn.execute("UPDATE tracks SET details_at = ? WHERE id = ?", (now, snapshot["track"]["id"]))
            else:
                # A play without metadata still gets a track row, so stats
                # that join on tracks keep it.
                conn.execute("INSERT OR IGNORE INTO tracks (id, updated_at) VALUES (?, ?)",
                             (row[PLAY_COLUMNS.index("track_id")], now))
    return [row[0] for row, _ in parsed]


def store_details(conn, tracks, now=None):
    """Store track snapshots that the client looked up after the plays, with
    genres, moods, bpm, key and popularity. Marks each track as looked up.

    Raises ValueError for a malformed batch, before anything is written.
    """
    if not isinstance(tracks, list):
        raise ValueError('body must be {"tracks": [...]}')
    if len(tracks) > MAX_BATCH:
        raise ValueError(f"at most {MAX_BATCH} tracks per request")
    now = time.time() if now is None else now
    parsed = [parse_track(t, f"tracks[{i}]") for i, t in enumerate(tracks)]
    with conn:
        for snapshot in parsed:
            # A track that Tidal no longer has comes back without details,
            # but is still marked, so the client doesn't ask again.
            if snapshot["genres"] is None:
                snapshot["genres"] = []
            if snapshot["moods"] is None:
                snapshot["moods"] = []
            store_snapshot(conn, snapshot, now)
            conn.execute("UPDATE tracks SET details_at = ? WHERE id = ?", (now, snapshot["track"]["id"]))
    return [s["track"]["id"] for s in parsed]


DETAILS_STATUSES = ("complete", "no_genres", "not_found")


def details_counts(conn):
    """How many played tracks have their details, by status, and how many wait for them."""
    counts = {status: 0 for status in (*DETAILS_STATUSES, "missing", "unknown")}
    for status, n in conn.execute(
        """SELECT CASE WHEN t.details_at IS NULL THEN 'missing'
                       ELSE COALESCE(t.details_status, 'unknown') END, COUNT(*)
           FROM tracks t WHERE EXISTS (SELECT 1 FROM plays p WHERE p.track_id = t.id)
           GROUP BY 1"""
    ):
        counts[status if status in counts else "unknown"] += n
    return counts


def tracks_without_details(conn, limit=100):
    """Ids of played tracks whose details were never sent, most recently played first."""
    return [r[0] for r in conn.execute(
        """SELECT t.id FROM tracks t JOIN plays p ON p.track_id = t.id
           WHERE t.details_at IS NULL
           GROUP BY t.id ORDER BY MAX(p.started_at) DESC LIMIT ?""",
        (limit,),
    )]


def backup(conn, folder):
    """Copies the whole database to folder/musa-stats-<UTC time>.db and returns the path."""
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
    path = folder / f"musa-stats-{stamp}.db"
    # Two resets in one second would otherwise write the emptied database
    # over the first backup.
    n = 1
    while path.exists():
        n += 1
        path = folder / f"musa-stats-{stamp}-{n}.db"
    target = sqlite3.connect(path)
    try:
        conn.backup(target)
    finally:
        target.close()
    return path


def reset(conn):
    """Deletes every play and the track, album and artist rows. Returns the number of plays deleted."""
    with conn:
        deleted = conn.execute("SELECT COUNT(*) FROM plays").fetchone()[0]
        for table in ("plays", "track_artists", "track_genres", "track_moods", "tracks", "albums", "artists"):
            conn.execute(f"DELETE FROM {table}")
    return deleted
