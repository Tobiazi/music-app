"""Track details (POST /api/tracks) and the endpoints that read them, on top
of the sample history in tests/sample.py.

This week's listens: t1 twice, t3 twice, t4 twice, t5 once and 6000 once.
With the genres below that is pop 4, jazz 2.5 and soul 0.5 weighted listens,
and 6000 has no genre. The week before has t1 and t2 once: pop 1.5 and
electronic 0.5.
"""
import json
import sqlite3

import pytest

import db
from tests.conftest import AUTH
from tests.test_endpoints import dig

DETAILS = [
    {"id": "t1", "genres": [{"genreName": "Pop"}], "toneTags": ["Happy", "Energetic"], "bpm": 121,
     "key": "FSharp", "keyScale": "MINOR", "popularity": 0.8},
    {"id": "t2", "genres": ["pop", "Electronic"]},
    {"id": "t3", "genres": ["jazz"], "toneTags": ["Calm"], "bpm": 95, "key": "C", "keyScale": "MAJOR",
     "popularity": 0.4},
    {"id": "t4", "genres": ["pop"], "bpm": 128, "key": "AFlat", "keyScale": "MAJOR", "popularity": 0.6},
    {"id": "t5", "genres": ["jazz", "Soul"]},
]


@pytest.fixture
def taste_client(sample_client):
    res = sample_client.post("/api/tracks", json={"tracks": DETAILS}, headers=AUTH)
    assert res.status_code == 200, res.json
    return sample_client


CASES = [
    ("top-genres?period=7d", "items.#", 3),
    ("top-genres?period=7d", "items.0.genre", "pop"),
    ("top-genres?period=7d", "items.0.weighted_listens", 4.0),
    ("top-genres?period=7d", "items.0.share", 0.571),
    ("top-genres?period=7d", "items.1", {"genre": "jazz", "weighted_listens": 2.5, "minutes": 6.5, "share": 0.357,
                                         "series": [{"t": f"2026-06-{d:02d}", "listens": {13: 1.0, 14: 0.5, 15: 1.0}.get(d, 0)}
                                                    for d in range(9, 16)]}),
    ("top-genres?period=7d", "items.2.genre", "soul"),
    ("top-genres?period=7d", "coverage", 0.875),
    ("top-moods?period=7d", "items.#", 3),
    ("top-moods?period=7d", "items.0.mood", "calm"),
    ("top-moods?period=7d", "items.0.weighted_listens", 2.0),
    ("top-moods?period=7d", "items.1.mood", "energetic"),
    ("top-moods?period=7d", "coverage", 0.5),
    ("genre-timeline?period=7d", "bucket", "day"),
    ("genre-timeline?period=7d", "genres", ["pop", "jazz", "soul"]),
    ("genre-timeline?period=7d&top=1", "genres", ["pop", "other"]),
    ("genre-timeline?period=7d", "items.#", 7),
    ("genre-timeline?period=7d", "items.5.genres", [{"genre": "pop", "weighted_listens": 1.0, "share": 0.5},
                                                    {"genre": "jazz", "weighted_listens": 0.5, "share": 0.25},
                                                    {"genre": "soul", "weighted_listens": 0.5, "share": 0.25}]),
    ("genre-timeline?period=7d&top=1", "items.6.genres", [{"genre": "pop", "weighted_listens": 1.0, "share": 0.5},
                                                          {"genre": "other", "weighted_listens": 1.0, "share": 0.5}]),
    ("genre-timeline?period=7d", "items.0.weighted_listens", 0.0),
    ("genre-trends?period=7d", "items", [
        {"genre": "jazz", "weighted_listens": 2.5, "share": 0.357, "previous_share": 0.0, "share_change": 35.7},
        {"genre": "soul", "weighted_listens": 0.5, "share": 0.071, "previous_share": 0.0, "share_change": 7.1}]),
    ("genre-trends?period=7d&direction=falling", "items.0.genre", "electronic"),
    ("genre-trends?period=7d&direction=falling", "items.0.share_change", -25.0),
    ("genre-trends?period=7d&direction=falling", "items.1.genre", "pop"),
    ("genre-trends?period=7d&direction=falling", "items.1.share_change", -17.9),
    ("genre-trends?period=all", "items", []),
    ("taste-shifts?period=7d", "items.1", {"t": "2026-06-10", "weighted_listens": 2.0, "top_genre": "pop",
                                           "top_share": 1.0, "genre_count": 1, "diversity": 0.0,
                                           "similarity": None}),
    ("taste-shifts?period=7d", "items.3.top_genre", None),
    ("taste-shifts?period=7d", "items.4.similarity", 0.0),
    ("taste-shifts?period=7d", "items.5.similarity", 0.408),
    ("taste-shifts?period=7d", "items.5.diversity", 0.946),
    ("taste-shifts?period=7d", "items.6.similarity", 0.866),
    ("taste-shifts?period=7d", "switches", [{"t": "2026-06-13", "from": "pop", "to": "jazz"},
                                            {"t": "2026-06-14", "from": "jazz", "to": "pop"},
                                            {"t": "2026-06-15", "from": "pop", "to": "jazz"}]),
    ("taste-shifts?period=7d&bucket=week", "items.#", 2),  # Tuesday to Monday touches two weeks
    ("release-years?period=7d", "items", [{"value": "2020s", "listens": 7, "minutes": 21.2, "share": 1.0}]),
    ("release-years?period=7d&by=year", "items.0.value", "2020"),
    ("release-years?period=7d&by=year", "items.0.listens", 4),
    ("release-years?period=7d&by=year", "items.1.listens", 3),
    ("release-years?period=7d", "median_year", 2020),
    ("tempo?period=7d", "items.#", 15),
    ("tempo?period=7d", "items.4", {"from_bpm": 90, "to_bpm": 100, "listens": 3, "share": 0.429}),
    ("tempo?period=7d", "items.7.listens", 4),
    ("tempo?period=7d", "average_bpm", 111.0),
    ("keys?period=7d", "items", [{"value": "A♭ major", "listens": 2, "minutes": 6.0, "share": 0.333},
                                 {"value": "C major", "listens": 2, "minutes": 4.5, "share": 0.333},
                                 {"value": "F♯ minor", "listens": 2, "minutes": 6.7, "share": 0.333}]),
    ("keys?period=7d", "minor_share", 0.333),
    ("popularity?period=7d", "average", 0.6),
    ("popularity?period=7d", "items.1", {"t": "2026-06-10", "popularity": 0.7, "listens": 2}),
    ("popularity?period=7d", "items.0.popularity", None),
    ("variety?period=7d", "item", {"listens": 8, "tracks": 5, "artists": 3, "genre_count": 3,
                                   "top_artist_share": 0.444, "top5_artist_share": 1.0, "repeat_rate": 1.6,
                                   "diversity": 0.797}),
    # habits
    ("hours?period=7d", "items.#", 24),
    ("hours?period=7d", "items.8", {"hour": 8, "listens": 2, "minutes": 4.8, "share": 0.25}),
    ("weekdays?period=7d", "items.0", {"weekday": 1, "listens": 2, "minutes": 4.8, "share": 0.25}),
    ("weekdays?period=7d", "items.6.listens", 2),
    ("sessions?period=7d", "total", 6),
    ("sessions?period=7d", "longest_minutes", 5.3),
    ("sessions?period=7d", "longest_date", "2026-06-10"),
    ("sessions?period=7d", "average_minutes", 4.1),
    ("sessions?period=7d", "items.6", {"t": "2026-06-15", "sessions": 1, "minutes": 4.8, "average_minutes": 4.8}),
    ("sessions?period=7d", "items.0", {"t": "2026-06-09", "sessions": 0, "minutes": 0.0, "average_minutes": 0.0}),
    ("familiarity?period=7d", "items.1", {"t": "2026-06-10", "new_listens": 1, "familiar_listens": 1,
                                          "new_share": 0.5}),
    ("familiarity?period=7d", "items.5.new_listens", 1),
    ("familiarity?period=7d", "items.0.new_share", None),
    ("on-repeat?period=7d", "items", []),
    ("on-repeat?period=7d&count=all", "items.0.id", "t1"),
    ("on-repeat?period=7d&count=all", "items.0.date", "2026-06-13"),
    ("on-repeat?period=7d&count=all", "items.0.listens", 2),
    ("on-repeat?period=7d&count=all", "items.0.title", "Dawn"),
]


@pytest.mark.parametrize("endpoint, path, expected", CASES, ids=[f"{e} {p}" for e, p, _ in CASES])
def test_endpoint(taste_client, endpoint, path, expected):
    res = taste_client.get(f"/api/stats/{endpoint}")
    assert res.status_code == 200, res.json
    assert dig(res.json, path) == expected


def test_genre_stats_are_empty_without_details(sample_client):
    body = sample_client.get("/api/stats/top-genres?period=7d").json
    assert body["items"] == []
    assert body["coverage"] == 0.0
    assert sample_client.get("/api/stats/taste-shifts?period=7d").json["switches"] == []
    assert sample_client.get("/api/stats/variety?period=7d").json["item"]["diversity"] is None


def test_details_need_the_token(sample_client):
    assert sample_client.post("/api/tracks", json={"tracks": DETAILS}).status_code == 401


def test_missing_details_lists_played_tracks_until_sent(sample_client):
    ids = sample_client.get("/api/tracks/missing-details").json["ids"]
    assert set(ids) == {"t1", "t2", "t3", "t4", "t5", "6000"}
    assert ids[0] in ("t1", "t3")  # played last, at 08:00 and 08:06 today
    sample_client.post("/api/tracks", json={"tracks": DETAILS}, headers=AUTH)
    assert sample_client.get("/api/tracks/missing-details").json["ids"] == ["6000"]
    # A track Tidal no longer has is sent without details and still counts as sent.
    sample_client.post("/api/tracks", json={"tracks": [{"id": "6000"}]}, headers=AUTH)
    assert sample_client.get("/api/tracks/missing-details").json["ids"] == []


def test_a_play_can_carry_the_details(client):
    from tests import sample
    play = sample.plays()[0]
    play["track"] = {**play["track"], "genres": ["Pop"], "toneTags": ["Happy"], "bpm": 120}
    assert client.post("/api/plays", json={"plays": [play]}, headers=AUTH).status_code == 200
    assert client.get("/api/tracks/missing-details").json["ids"] == []
    genres = client.get("/api/stats/top-genres?period=7d").json["items"]
    assert [(g["genre"], g["weighted_listens"]) for g in genres] == [("pop", 1.0)]
    # The same track played again without details keeps them.
    del play["track"]["genres"], play["track"]["toneTags"]
    play["id"] = "sample-again"
    client.post("/api/plays", json={"plays": [play]}, headers=AUTH)
    assert client.get("/api/tracks/missing-details").json["ids"] == []
    assert client.get("/api/stats/top-genres?period=7d").json["items"][0]["weighted_listens"] == 2.0


def test_details_status_counts_played_tracks(sample_client):
    assert sample_client.get("/api/tracks/details-status").json == {
        "complete": 0, "no_genres": 0, "not_found": 0, "missing": 6, "unknown": 0}
    sample_client.post("/api/tracks", headers=AUTH, json={"tracks": [
        {"id": "t1", "genres": ["pop"], "detailsStatus": "complete"},
        {"id": "t2", "genres": [], "detailsStatus": "no_genres"},
        {"id": "6000", "detailsStatus": "not_found"},
        {"id": "t3", "genres": ["jazz"]},
    ]})
    assert sample_client.get("/api/tracks/details-status").json == {
        "complete": 1, "no_genres": 1, "not_found": 1, "missing": 2, "unknown": 1}


def test_new_details_replace_genres_and_plays_keep_them(taste_client):
    taste_client.post("/api/tracks", json={"tracks": [{"id": "t3", "genres": ["blues"]}]}, headers=AUTH)
    genres = [r["genre"] for r in taste_client.get("/api/stats/top-genres?period=7d").json["items"]]
    assert "blues" in genres and "jazz" in genres  # t5 is still jazz
    # A play's own snapshot has no genres, so it leaves them alone.
    from tests import sample
    taste_client.post("/api/plays", json={"plays": sample.plays()[:3]}, headers=AUTH)
    genres = [r["genre"] for r in taste_client.get("/api/stats/top-genres?period=7d").json["items"]]
    assert "blues" in genres


@pytest.mark.parametrize("body, message", [
    ({"tracks": "x"}, "tracks"),
    ({"tracks": [{"id": "t1", "genres": "pop"}]}, "genres must be a list"),
    ({"tracks": [{"id": "t1", "genres": [3]}]}, "genres must hold names"),
    ({"tracks": [{"title": "no id"}]}, "id is required"),
])
def test_bad_details_are_refused(sample_client, body, message):
    res = sample_client.post("/api/tracks", json=body, headers=AUTH)
    assert res.status_code == 400
    assert message in res.json["error"]


def test_an_older_database_gets_the_new_column(tmp_path):
    path = tmp_path / "old.db"
    conn = sqlite3.connect(path)
    conn.execute("CREATE TABLE tracks (id TEXT PRIMARY KEY, title TEXT, version TEXT, isrc TEXT, "
                 "duration_ms INTEGER, explicit INTEGER, bpm REAL, key TEXT, key_scale TEXT, popularity REAL, "
                 "album_id TEXT, track_number INTEGER, volume_number INTEGER, artist_names TEXT, raw TEXT, "
                 "updated_at REAL)")
    conn.execute("INSERT INTO tracks (id, title) VALUES ('x', 'Old')")
    conn.commit()
    conn.close()
    db.init_db(path)
    conn = db.connect(path)
    assert [dict(r) for r in conn.execute("SELECT id, title, details_at FROM tracks")] == [
        {"id": "x", "title": "Old", "details_at": None}]
    conn.close()


def test_details_keep_the_play_snapshot(client, tmp_path):
    from tests import sample
    play = sample.plays()[0]
    play["track"] = {**play["track"], "mediaTags": ["LOSSLESS"]}
    client.post("/api/plays", json={"plays": [play]}, headers=AUTH)
    track_id = play["track"]["id"]
    details = {"id": track_id, "detailsStatus": "complete", "genres": ["Pop"], "bpm": 120}
    assert client.post("/api/tracks", json={"tracks": [details]}, headers=AUTH).status_code == 200
    conn = sqlite3.connect(tmp_path / "test.db")
    raw = json.loads(conn.execute("SELECT raw FROM tracks WHERE id = ?", (track_id,)).fetchone()[0])
    assert raw["mediaTags"] == ["LOSSLESS"] and raw["bpm"] == 120
