import json
import sqlite3

import pytest

import db
from tests.conftest import AUTH, post


def rows(app_db, sql, *params):
    conn = sqlite3.connect(app_db)
    conn.row_factory = sqlite3.Row
    try:
        return [dict(r) for r in conn.execute(sql, params)]
    finally:
        conn.close()


@pytest.fixture
def dbfile(tmp_path):
    return tmp_path / "test.db"


def play(i, **extra):
    return {"id": f"play-{i:04d}", "started_at": 1_781_500_000 + i * 300, "ms_played": 180_000,
            "duration_ms": 200_000, "track_id": "111", **extra}


SNAPSHOT = {
    "id": "111",
    "title": "Get Lucky",
    "version": "Radio Edit",
    "isrc": "USQX91300108",
    "duration": "PT4M8S",
    "explicit": False,
    "bpm": 116,
    "key": "FSharp",
    "keyScale": "MINOR",
    "popularity": 0.81,
    "trackNumber": 8,
    "mediaTags": ["LOSSLESS"],
    "album": {"id": "222", "title": "Random Access Memories", "releaseDate": "2013-05-17",
              "barcodeId": "886443927087", "image": "https://resources.tidal.com/images/a/640x640.jpg",
              "numberOfItems": 13, "type": "ALBUM"},
    "artists": [
        {"id": "333", "name": "Daft Punk", "image": "https://resources.tidal.com/images/b/750x750.jpg"},
        {"id": "444", "name": "Pharrell Williams"},
    ],
}


def test_batch_is_stored_and_ids_returned(client, dbfile):
    batch = [play(i) for i in range(3)]
    res = post(client, batch)
    assert res.status_code == 200
    assert res.json == {"stored": ["play-0000", "play-0001", "play-0002"]}
    assert rows(dbfile, "SELECT COUNT(*) AS n FROM plays")[0]["n"] == 3


def test_resending_a_batch_updates_instead_of_duplicating(client, dbfile):
    post(client, [play(1), play(2)])
    res = post(client, [play(1, ms_played=200_000), play(2)])
    assert res.json == {"stored": ["play-0001", "play-0002"]}
    stored = rows(dbfile, "SELECT id, ms_played FROM plays ORDER BY id")
    assert stored == [{"id": "play-0001", "ms_played": 200_000}, {"id": "play-0002", "ms_played": 180_000}]


def test_unknown_fields_go_to_extra_and_known_ones_to_columns(client, dbfile):
    post(client, [play(1, shuffle=True, repeat_mode="all", output_route="AirPods Pro", network="wifi",
                       reported_to_tidal=False, start_position_ms=5000, paused_ms=1200,
                       context={"type": "album", "id": "222"}, events=[{"t": 3, "type": "pause"}],
                       lyrics_shown=True)])
    row = rows(dbfile, "SELECT * FROM plays")[0]
    assert row["shuffle"] == 1 and row["reported_to_tidal"] == 0
    assert row["repeat_mode"] == "all" and row["output_route"] == "AirPods Pro" and row["network"] == "wifi"
    assert row["start_position_ms"] == 5000 and row["paused_ms"] == 1200
    assert json.loads(row["context"]) == {"type": "album", "id": "222"}
    assert json.loads(row["events"]) == [{"t": 3, "type": "pause"}]
    assert json.loads(row["extra"]) == {"lyrics_shown": True}


def test_local_date_hour_and_weekday_are_stored(client, dbfile):
    # 2026-06-14 20:59:59 UTC is 23:59:59 on Sunday in Helsinki.
    post(client, [play(1, started_at=1_781_470_799)])
    row = rows(dbfile, "SELECT local_date, local_hour, local_weekday FROM plays")[0]
    assert row == {"local_date": "2026-06-14", "local_hour": 23, "local_weekday": 7}


def test_metadata_snapshot_is_normalized(client, dbfile):
    post(client, [{"id": "play-meta-1", "started_at": 1_781_500_000, "ms_played": 200_000, "track": SNAPSHOT}])
    track = rows(dbfile, "SELECT * FROM tracks")[0]
    assert track["title"] == "Get Lucky" and track["version"] == "Radio Edit"
    assert track["duration_ms"] == 248_000 and track["bpm"] == 116 and track["key_scale"] == "MINOR"
    assert track["explicit"] == 0 and track["track_number"] == 8 and track["album_id"] == "222"
    assert json.loads(track["artist_names"]) == ["Daft Punk", "Pharrell Williams"]
    assert json.loads(track["raw"])["mediaTags"] == ["LOSSLESS"]
    album = rows(dbfile, "SELECT * FROM albums")[0]
    assert album["title"] == "Random Access Memories" and album["release_date"] == "2013-05-17"
    assert album["barcode_id"] == "886443927087" and album["album_type"] == "ALBUM"
    assert json.loads(album["artist_names"]) == ["Daft Punk", "Pharrell Williams"]
    artists = rows(dbfile, "SELECT a.id, a.name, a.image, ta.position FROM artists a "
                           "JOIN track_artists ta ON ta.artist_id = a.id ORDER BY ta.position")
    assert [(a["id"], a["position"]) for a in artists] == [("333", 0), ("444", 1)]
    assert artists[0]["image"].endswith("750x750.jpg")
    played = rows(dbfile, "SELECT track_id, duration_ms, isrc FROM plays")[0]
    assert played == {"track_id": "111", "duration_ms": 248_000, "isrc": "USQX91300108"}


def test_partial_snapshot_keeps_stored_fields(client, dbfile):
    post(client, [{"id": "play-meta-1", "started_at": 1_781_500_000, "track": SNAPSHOT}])
    post(client, [{"id": "play-meta-2", "started_at": 1_781_500_300,
                   "track": {"id": "111", "popularity": 0.9, "artists": [{"id": "333", "name": "Daft Punk"}]}}])
    track = rows(dbfile, "SELECT title, popularity, artist_names FROM tracks")[0]
    assert track["title"] == "Get Lucky" and track["popularity"] == 0.9
    assert json.loads(track["artist_names"]) == ["Daft Punk"]
    assert rows(dbfile, "SELECT COUNT(*) AS n FROM track_artists")[0]["n"] == 1


def test_play_without_snapshot_gets_a_stub_track(client, dbfile):
    post(client, [play(1)])
    assert rows(dbfile, "SELECT id, title FROM tracks") == [{"id": "111", "title": None}]


@pytest.mark.parametrize("bad, message", [
    ({"started_at": 1.0, "track_id": "1"}, "play.id"),
    ({"id": "short", "started_at": 1.0, "track_id": "1"}, "play.id"),
    ({"id": "x" * 65, "started_at": 1.0, "track_id": "1"}, "play.id"),
    ({"id": "play-0001", "track_id": "1"}, "started_at"),
    ({"id": "play-0001", "started_at": "yesterday", "track_id": "1"}, "started_at"),
    ({"id": "play-0001", "started_at": 1.0}, "track_id"),
    ({"id": "play-0001", "started_at": 1.0, "track_id": "1", "ms_played": "long"}, "ms_played"),
    ({"id": "play-0001", "started_at": 1.0, "track_id": "1", "shuffle": "yes"}, "shuffle"),
    ({"id": "play-0001", "started_at": 1.0, "track_id": "1", "track": {"id": "2"}}, "differs"),
    ({"id": "play-0001", "started_at": 1.0, "track": {"title": "No id"}}, "track.id"),
    ({"id": "play-0001", "started_at": 1.0, "track": {"id": "2", "duration": "4 minutes"}}, "duration"),
    ({"id": "play-0001", "started_at": 1.0, "track": {"id": "2", "artists": "Daft Punk"}}, "artists"),
    ("not an object", "object"),
])
def test_invalid_plays_are_rejected(client, dbfile, bad, message):
    res = post(client, [play(1), bad])
    assert res.status_code == 400
    assert message in res.json["error"]
    # A bad play rejects the whole batch, so the client keeps all of it.
    assert rows(dbfile, "SELECT COUNT(*) AS n FROM plays")[0]["n"] == 0


@pytest.mark.parametrize("body", [None, {}, {"plays": "x"}, [1, 2]])
def test_body_must_hold_a_plays_list(client, body):
    res = client.post("/api/plays", json=body, headers=AUTH)
    assert res.status_code == 400


def test_batch_size_is_limited(client):
    res = post(client, [play(i) for i in range(db.MAX_BATCH + 1)])
    assert res.status_code == 400
    assert "at most" in res.json["error"]


@pytest.mark.parametrize("text, ms", [
    ("PT4M8S", 248_000), ("PT30S", 30_000), ("PT1H2M3.5S", 3_723_500), ("PT5M", 300_000), ("P1DT1S", 86_401_000),
])
def test_iso_durations(text, ms):
    assert db.parse_duration_ms(text) == ms


@pytest.mark.parametrize("text", ["", "P", "PT", "4:08", "PT4X"])
def test_bad_iso_durations(text):
    with pytest.raises(ValueError):
        db.parse_duration_ms(text)


def test_recent_plays_are_paged_newest_first(client):
    post(client, [play(i, track={**SNAPSHOT}, track_id=None) for i in range(5)])
    first = client.get("/api/plays?limit=2").json
    assert [p["id"] for p in first["items"]] == ["play-0004", "play-0003"]
    assert first["items"][0]["title"] == "Get Lucky"
    assert first["items"][0]["artist_names"] == ["Daft Punk", "Pharrell Williams"]
    assert first["items"][0]["is_listen"] is True
    second = client.get(f"/api/plays?limit=2&before={first['next_before']}").json
    assert [p["id"] for p in second["items"]] == ["play-0002", "play-0001"]
    last = client.get(f"/api/plays?limit=2&before={second['next_before']}").json
    assert [p["id"] for p in last["items"]] == ["play-0000"]
    assert last["next_before"] is None
    assert client.get("/api/plays?limit=x").status_code == 400


def test_plays_that_start_together_are_not_skipped_between_pages(client):
    post(client, [play(i, started_at=1_781_500_000) for i in range(3)])
    seen, query = [], "/api/plays?limit=2"
    while query:
        page = client.get(query).json
        seen += [p["id"] for p in page["items"]]
        query = (f"/api/plays?limit=2&before={page['next_before']}&after_id={page['next_after_id']}"
                 if page["next_before"] is not None else None)
    assert sorted(seen) == ["play-0000", "play-0001", "play-0002"] and len(seen) == 3
