"""Edge cases of ingest, access, reads and uploads."""
import gzip
import json
import random
import runpy
import shutil
import sqlite3
import subprocess
import sys
import threading
import zlib
from datetime import date, datetime, timezone
from pathlib import Path

import flask
import pytest

import db
import server
import stats
from stats import core, taste
from tests import sample
from tests.conftest import AUTH, TOKEN, post

ROOT = Path(server.__file__).resolve().parent
START = 1_781_500_000  # 2026-06-15 in Helsinki, today in these tests


def play(i, **extra):
    return {"id": f"play-{i:04d}", "started_at": START + i * 300, "ms_played": 180_000,
            "duration_ms": 200_000, "track_id": "111", **extra}


def raw_post(client, text, path="/api/plays"):
    return client.post(path, data=text, headers=AUTH)


def one_play(fields):
    return '{"plays": [{"id": "play-bad-1", "started_at": %d, "track_id": "1", %s}]}' % (START, fields)


@pytest.fixture
def quiet(app):
    """A client that answers 500 instead of raising, as the real server does."""
    app.testing = False
    return app.test_client()


# ---- Findings --------------------------------------------------------------
def test_a_play_that_arrives_during_a_reset_is_not_lost(tmp_path, monkeypatch):
    """The play is answered as stored, so the phone deletes it, and
    then it is neither in the database nor in the backup."""
    app = server.create_app(db_path=tmp_path / "r.db", token=TOKEN)
    post(app.test_client(), [play(1)])
    original, late = db.backup, {}

    def upload():
        late["stored"] = post(app.test_client(), [play(2)]).json["stored"]

    def backup_then_upload(*args):
        path = original(*args)
        late["thread"] = threading.Thread(target=upload)
        late["thread"].start()
        late["thread"].join(0.7)  # with a lock held, the upload waits for the reset
        return path

    monkeypatch.setattr(db, "backup", backup_then_upload)
    backup = app.test_client().post("/api/reset", headers=AUTH).json["backup"]
    late["thread"].join()
    assert late["stored"] == ["play-0002"]
    kept = []
    for path in (tmp_path / "r.db", tmp_path / "backups" / backup):
        conn = sqlite3.connect(path)
        kept += [r[0] for r in conn.execute("SELECT id FROM plays")]
        conn.close()
    assert sorted(kept) == ["play-0001", "play-0002"]


@pytest.mark.parametrize("path", ["summary?period=all", "top-tracks?period=all", "track/111", "track/111/dates",
                                  "summary?to=2026-06-15"])
def test_one_play_from_a_wrong_clock_does_not_break_all_time(client, path):
    """A phone clock before 2000 gives one play at the epoch."""
    post(client, [play(1), play(2, started_at=0)])
    res = client.get(f"/api/stats/{path}")
    assert res.status_code == 200, res.json


def test_a_title_sent_later_is_stored(client):
    """upsert skips the first column, which is title or name, not id."""
    post(client, [play(1)])  # no snapshot: a track row without a title
    for n in ("First", "Second"):
        track = {"id": "111", "title": n, "version": n, "album": {"id": "2", "title": n}, "artists": [{"id": "3", "name": n}]}
        assert client.post("/api/tracks", json={"tracks": [track]}, headers=AUTH).status_code == 200
        item = client.get("/api/stats/track/111").json["item"]
        assert (item["version"], item["title"], item["album_title"], item["artist_names"]) == (n, n, n, [n])
        assert client.get("/api/stats/artist/3").json["item"]["name"] == n


@pytest.mark.parametrize("fields", ['"ms_played": 1e300', f'"ms_played": {2**63}', '"paused_ms": -1e19',
                                    '"track": {"id": "1", "trackNumber": 1e30}', '"started_at": 1e18',
                                    '"device": "\\ud800"'])
def test_an_unstorable_value_is_a_400_that_names_the_play(quiet, fields):
    """The app leaves out only a play that a 400 names. A 500 makes
    it send the same batch again for good, so no later play gets through."""
    res = raw_post(quiet, one_play(fields))
    assert (res.status_code, "play-bad-1" in res.json["error"]) == (400, True), res.json


@pytest.mark.parametrize("body", ['{"tracks": [5]}', '{"tracks": [null]}', '{"tracks": [{"id": "1", "album": 5}]}',
                                  '{"tracks": [{"id": "1", "artists": ["x"]}]}', '{"tracks": [{"id": "1", "trackNumber": 1e30}]}',
                                  '{"tracks": ' + "[" * 100_000 + "]" * 100_000 + "}"],
                         ids=["number", "null", "album", "artist", "track number", "nested"])
def test_malformed_details_are_a_400(quiet, body):
    assert raw_post(quiet, body, "/api/tracks").status_code == 400


@pytest.mark.parametrize("fields", ['"ms_played": 9000000000000000000', '"context": {"type": NaN}',
                                    '"ms_played": 60000, "context": ' + "[" * 1500 + "]" * 1500],
                         ids=["sum overflow", "NaN", "nested"])
def test_no_stored_play_breaks_the_stats(quiet, fields):
    """These are stored, and then a stat fails for every request:
    integer overflow in SUM, NaN in the answer, and malformed JSON."""
    post(quiet, [play(1, ms_played=9 * 10**18 if "9000" in fields else 180_000)])
    raw_post(quiet, one_play(fields))
    for path in ("/api/stats/summary?count=all", "/api/stats/breakdown?by=context_type&count=all", "/api/plays"):
        res = quiet.get(path)
        assert res.status_code == 200 and "NaN" not in res.text, (path, res.status_code)


def test_three_genres_of_one_listen_have_a_third_each(client):
    """API.md: "so shares add up to 1". They were 0.3 each."""
    post(client, [play(1, track={"id": "111", "genres": ["a", "b", "c"]})])
    assert [g["share"] for g in client.get("/api/stats/top-genres").json["items"]] == [0.333] * 3


@pytest.mark.parametrize("days", [[400], [-2, -1, 0, 1], [0, 400]])
def test_the_streak_ignores_plays_from_the_future(client, days):
    """Plays dated after today come from a phone clock set ahead."""
    post(client, [play(i, started_at=START + d * 86_400) for i, d in enumerate(days)])
    want = {(400,): 0, (-2, -1, 0, 1): 3, (0, 400): 1}[tuple(days)]
    assert client.get("/api/stats/streaks").json["item"]["current_days"] == want


def test_an_empty_token_file_does_not_open_the_api(tmp_path, monkeypatch):
    """token.txt is created before it is written, so a full disk or
    a kill leaves it empty, and then "Authorization: Bearer " is accepted."""
    (tmp_path / "token.txt").write_text("")
    monkeypatch.delenv("MUSA_TOKEN", raising=False)
    monkeypatch.setattr(server, "HERE", tmp_path)
    try:
        app = server.create_app(db_path=tmp_path / "t.db")
    except (RuntimeError, SystemExit):
        return  # refusing to start is fine too
    res = app.test_client().post("/api/plays", json={"plays": []}, headers={"Authorization": "Bearer "})
    assert res.status_code == 401


def test_the_sample_script_handles_a_range_without_plays(tmp_path):
    """Seed 27 skips its only day."""
    run = subprocess.run([sys.executable, ROOT / "scripts/sample_data.py", "--db", tmp_path / "s.db", "--days", "1",
                          "--seed", "27", "--end", "2026-12-22"], capture_output=True, text=True)
    assert run.returncode == 0, run.stderr


# ---- Ingest ----------------------------------------------------------------
@pytest.mark.parametrize("fields, message", [
    ('"ms_played": true', "ms_played must be a number"), ('"ms_played": "1"', "ms_played must be a number"),
    ('"ms_played": NaN', "finite"), ('"duration_ms": Infinity', "finite"), ('"ended_at": "x"', "ended_at must be a number"),
    ('"device": 1.5', "device must be a string"), ('"device": ["x"]', "device must be a string"),
    ('"shuffle": "no"', "shuffle must be true or false"), ('"started_at": true', "started_at"),
    ('"started_at": null', "started_at"), ('"started_at": 1e12', "out of range"), ('"track_id": ""', "track_id is required"),
    ('"track_id": [1]', "track_id must be a string"), ('"track": 5', "track must be an object"),
    ('"track": []', "track must be an object"), ('"track": {"id": ""}', "track.id is required"),
    ('"track": {"id": true}', "track.id is required"), ('"track": {"id": "1", "duration": 5}', "ISO 8601"),
    ('"track": {"id": "1", "genres": {}}', "genres must be a list"), ('"track": {"id": "1", "artists": [{"name": "x"}]}', "artists[0].id"),
    ('"track": {"id": "1", "album": {"title": "x"}}', "album.id is required"), ('"track": {"id": "1", "bpm": "fast"}', "bpm must be a number"),
])
def test_malformed_play_fields(client, tmp_path, fields, message):
    res = raw_post(client, one_play(fields))
    assert res.status_code == 400
    assert message in res.json["error"] and "play-bad-1" in res.json["error"]
    assert client.get("/api/plays").json["items"] == []


@pytest.mark.parametrize("body", [b"", b"{", b"\xff\xfe\x00", b"null", b"[]", b'"plays"', b'{"plays": null}', b'{"plays": {}}'])
def test_malformed_bodies(client, body):
    res = raw_post(client, body)
    assert res.status_code == 400 and "plays" in res.json["error"]


def test_values_are_stored_with_the_type_of_their_column(client, tmp_path):
    raw_post(client, one_play('"ms_played": 1999.9, "ended_at": 5, "shuffle": 7, "device": 12, "isrc": null, "new": [1]'))
    conn = sqlite3.connect(tmp_path / "test.db")
    row = conn.execute("SELECT ms_played, typeof(ms_played), typeof(ended_at), shuffle, device, typeof(device), isrc, extra, "
                       "typeof(started_at) FROM plays").fetchone()
    conn.close()
    assert row == (1999, "integer", "real", 1, "12", "text", None, '{"new": [1]}', "real")


def test_empty_and_repeated_ids_in_a_batch(client):
    assert post(client, []).json == {"stored": []}
    assert post(client, [play(1, ms_played=1), play(1, ms_played=2)]).json["stored"] == ["play-0001"] * 2
    assert [p["ms_played"] for p in client.get("/api/plays").json["items"]] == [2]


def test_a_resent_play_replaces_every_field_and_its_day(client):
    post(client, [play(1, end_reason="stopped", context={"type": "album"}, device="x")])
    post(client, [play(1, started_at=START - 86_400, track_id="222")])
    items = client.get("/api/plays").json["items"]
    assert len(items) == 1
    assert (items[0]["track_id"], items[0]["local_date"], items[0]["end_reason"], items[0]["context"], items[0]["device"]) == (
        "222", "2026-06-14", None, None, None)


FIELDS = {"track": ["version", "isrc", "bpm", "key", "keyScale", "popularity", "trackNumber", "explicit"],
          "album": ["releaseDate", "image", "type", "numberOfItems"], "artist": ["image", "popularity"]}
COLUMNS = {"keyScale": "key_scale", "trackNumber": "track_number", "releaseDate": "release_date", "type": "album_type",
           "numberOfItems": "number_of_items"}


@pytest.mark.parametrize("names", [False, True], ids=["other fields", "title and name"])
def test_random_partial_snapshots_match_a_model(client, tmp_path, names):
    """A sent value replaces, a missing or null one keeps, lists replace."""
    rng = random.Random(5)
    model = {"track": {}, "album": {}, "artist": {}}
    links, genres = {}, {}

    def part(kind, key):
        fields = FIELDS[kind] + ([{"track": "title", "album": "title", "artist": "name"}[kind]] if names else [])
        numeric = {"bpm", "popularity", "trackNumber", "numberOfItems"}
        obj = {f: rng.choice([None, True, False] if f == "explicit" else [None, rng.randint(0, 9)] if f in numeric
                             else [None, "", f"é{rng.randint(0, 99)}"]) for f in rng.sample(fields, rng.randint(0, len(fields)))}
        row = model[kind].setdefault(key, dict.fromkeys(fields))
        row.update({f: v for f, v in obj.items() if v is not None})
        return {"id": key, **obj}

    for i in range(1500):
        tid = f"t{rng.randint(0, 5)}"
        snap = part("track", tid)
        if rng.random() < 0.5:
            snap["album"] = part("album", f"al{rng.randint(0, 3)}")
            model["track"][tid]["album"] = snap["album"]["id"]
        if rng.random() < 0.5:
            ids = rng.sample(["a", "b", "c", "d"], rng.randint(0, 4))
            snap["artists"] = [part("artist", a) for a in ids]
            links[tid] = ids
        if rng.random() < 0.3:
            snap["genres"] = rng.choice([[], ["Pop"], [" hip  HOP ", "hip hop", ""], [{"name": "x"}, {"genreName": "y"}]])
            genres[tid] = {0: [], 1: ["pop"], 3: ["hip hop"], 2: ["x", "y"]}[len(snap["genres"])]
        assert post(client, [play(i, track_id=tid, track=snap)]).status_code == 200
    conn = db.connect(tmp_path / "test.db")
    for kind, table in (("track", "tracks"), ("album", "albums"), ("artist", "artists")):
        stored = {r["id"]: dict(r) for r in conn.execute(f"SELECT * FROM {table}")}
        assert set(stored) == set(model[kind])
        for key, row in model[kind].items():
            for f, v in row.items():
                assert stored[key][COLUMNS.get(f, "album_id" if f == "album" else f)] == v, (kind, key, f)
    for t in model["track"]:
        assert [r[0] for r in conn.execute("SELECT artist_id FROM track_artists WHERE track_id=? ORDER BY position", (t,))] == links.get(t, [])
        assert [r[0] for r in conn.execute("SELECT genre FROM track_genres WHERE track_id=? ORDER BY position", (t,))] == genres.get(t, [])
    conn.close()


def test_genres_that_are_blank_and_durations_in_ms(client, tmp_path):
    track = {"id": "1", "genres": [" ", "Pop", "pop"], "toneTags": [{"name": "Sad"}], "duration_ms": 61_000.0, "album_id": 7}
    assert raw_post(client, json.dumps({"tracks": [track]}), "/api/tracks").json == {"stored": ["1"]}
    conn = db.connect(tmp_path / "test.db")
    assert [r[0] for r in conn.execute("SELECT genre FROM track_genres")] == ["pop"]
    assert tuple(conn.execute("SELECT duration_ms, album_id FROM tracks").fetchone()) == (61_000, "7")
    conn.close()
    res = raw_post(client, json.dumps({"tracks": [{"id": str(i)} for i in range(db.MAX_BATCH + 1)]}), "/api/tracks")
    assert res.status_code == 400 and "at most" in res.json["error"]


def test_many_writers_and_readers_at_once(tmp_path):
    app = server.create_app(db_path=tmp_path / "c.db", token=TOKEN)
    codes = []

    def write(k):
        for j in range(5):
            batch = [play(k * 1000 + j * 20 + x, track_id=str(x), track={"id": str(x), "genres": ["a"], "artists": [{"id": "1"}]})
                     for x in range(20)]
            codes.append(post(app.test_client(), batch).status_code)

    def read():
        for _ in range(10):
            codes.append(app.test_client().get("/api/stats/summary?period=all").status_code)

    threads = [threading.Thread(target=write, args=(k,)) for k in range(8)] + [threading.Thread(target=read) for _ in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert set(codes) == {200} and len(codes) == 80
    conn = sqlite3.connect(tmp_path / "c.db")
    assert conn.execute("SELECT COUNT(*) FROM plays").fetchone()[0] == 800
    conn.close()


@pytest.mark.parametrize("length, code", [(7, 400), (8, 200), (64, 200), (65, 400)])
def test_id_lengths(client, length, code):
    assert post(client, [play(1, id="x" * length)]).status_code == code


def test_a_full_batch_is_stored(client):
    assert len(post(client, [play(i) for i in range(db.MAX_BATCH)]).json["stored"]) == db.MAX_BATCH


def test_the_examples_in_api_md_work(client):
    text = (ROOT / "API.md").read_text()
    blocks = [b.split("```")[0] for b in text.split("```json\n")[1:]]
    example, snapshot = json.loads(blocks[1]), json.loads(blocks[2])
    assert post(client, [{**example, "track": snapshot}]).json == {"stored": [example["id"]]}
    assert raw_post(client, blocks[3], "/api/tracks").json == {"stored": ["20115564"]}
    item = client.get("/api/plays").json["items"][0]
    shown = json.loads(blocks[4].replace("\u2026", ""))["items"][0]
    assert set(item) == set(shown)
    for key in set(shown) - {"id", "image", "context"}:
        assert item[key] == shown[key], key


# ---- Reads -----------------------------------------------------------------
@pytest.mark.parametrize("query, n", [("limit=0", 1), ("limit=-5", 1), ("limit=9999", 3), ("before=nan", 0), ("before=inf", 3),
                                      ("before=0", 0), ("before=", 3), (f"before={START + 600}&after_id=' OR 1=1 --", 3),
                                      ("before=%d&after_id=play-0002" % (START + 600), 2)])
def test_paging_limits(client, query, n):
    post(client, [play(i) for i in range(3)])
    assert len(client.get(f"/api/plays?{query}").json["items"]) == n


def test_paging_over_random_ties_returns_every_play_once(client):
    rng = random.Random(3)
    plays = [play(i, started_at=START + rng.randint(0, 9) / 8) for i in range(200)]
    post(client, plays)
    for limit in (1, 7, 200):
        seen, query = [], f"/api/plays?limit={limit}"
        while query:
            page = client.get(query).json
            seen += [p["id"] for p in page["items"]]
            query = page["next_before"] is not None and f"/api/plays?limit={limit}&before={page['next_before']!r}&after_id={page['next_after_id']}"
        assert seen == [p["id"] for p in sorted(plays, key=lambda p: (-p["started_at"], p["id"]))]


@pytest.mark.parametrize("path", ["top-tracks?by=listens;drop table plays", "breakdown?by=quality FROM plays --", "timeline?bucket=x' OR 1",
                                  "trends?group=x", "trends?direction=x", "summary?from=2026-01-01' OR '1'='1", "summary?count=x",
                                  "top-tracks?limit=-1", "top-tracks?limit=1.5", "summary?period=7d&to=2026-01-01", "summary?period=8d",
                                  "summary?from=2026-06-16&to=2026-06-15", "summary?from=2026-02-30"])
def test_bad_parameters_are_refused(client, path):
    res = client.get(f"/api/stats/{path}")
    assert res.status_code == 400 and res.json["error"]


def test_an_id_is_only_ever_a_value(client):
    evil = "x' OR '1'='1"
    post(client, [play(1), play(2, track_id=evil)])
    assert client.get("/api/stats/track/x%27%20OR%20%271%27=%271?count=all").json["item"]["plays"] == 1
    assert client.get("/api/stats/track/%27%20OR%201=1%20--").status_code == 404


def test_titles_are_never_markup_on_the_pages(client):
    evil = "</script><script>alert(1)</script>"
    post(client, [play(1, track_id="1", track={"id": "1", "title": evil, "album": {"id": "2", "title": evil}})])
    for path in ("/", "/views/track/1", "/views/top-tracks", "/views/track/%3Cscript%3Ealert(1)"):
        page = client.get(path)
        assert page.status_code == 200 and "alert(1)" not in page.text


def test_unknown_details_status_and_limits(client):
    post(client, [play(1)])
    raw_post(client, '{"tracks": [{"id": "111", "detailsStatus": "bogus"}, {"id": "never-played"}]}', "/api/tracks")
    assert client.get("/api/tracks/details-status").json == {"complete": 0, "no_genres": 0, "not_found": 0, "missing": 0, "unknown": 1}
    assert client.get("/api/tracks/missing-details?limit=x").status_code == 400
    assert client.get("/api/tracks/missing-details?limit=0").json == {"ids": []}


def test_the_catalog_describes_the_answers(client):
    post(client, sample.plays())
    ids = {"track": "t1", "album": "al1", "artist": "a1"}
    checks = {"integer": lambda v: type(v) is int, "number": lambda v: type(v) in (int, float), "string[]": lambda v: type(v) is list,
              "array": lambda v: type(v) is list, "object": lambda v: type(v) is dict}
    for st in client.get("/api/stats").json["endpoints"]:
        body = client.get(st["path"].replace("<id>", ids.get(st["name"].split("/")[0], ""))).json
        rows = body[st["returns"]]
        for row in rows if isinstance(rows, list) else [rows]:
            for key, v in row.items():
                assert v is None or checks.get(st["fields"][key]["type"], lambda v: type(v) is str)(v), (st["name"], key, v)


def test_api_md_names_every_endpoint_and_field():
    text = (ROOT / "API.md").read_text()
    table = text[text.index("### Endpoints"):text.index("## Prebuilt views")]
    for st in stats.REGISTRY.values():
        line = next((l for l in table.splitlines() if f"`{st.name}`" in l), None)
        assert line, f"{st.name} isn't in API.md"
        for name in st.params:
            assert name in line or "same" in line or name in ("bucket", "limit"), (st.name, name)


# ---- Access ----------------------------------------------------------------
@pytest.mark.parametrize("addr, ok", [("192.168.178.20", True), ("::ffff:192.168.178.20", True), ("192.168.179.1", False),
                                      ("100.63.255.255", False), ("100.64.0.0", True), ("fd7a:115c:a1e0::1", False),
                                      ("fe80::1%wlan0", False), ("::ffff:8.8.8.8", False), ("", False), (None, False),
                                      ("127.1", False), ("nonsense", False)])
def test_addresses_with_the_networks_the_service_uses(addr, ok):
    nets = server.parse_networks(" 192.168.178.0/24,192.168.1.0/24,100.64.0.0/10,,127.0.0.0/8,::1/128 ")
    assert server.address_allowed(addr, nets) is ok


def test_a_network_with_host_bits_stops_the_start():
    with pytest.raises(ValueError):
        server.parse_networks("192.168.178.38/24")


def test_forwarded_headers_change_nothing(client):
    spoof = {"X-Forwarded-For": "127.0.0.1", "X-Real-IP": "127.0.0.1", "Forwarded": "for=127.0.0.1"}
    assert client.get("/api/plays", headers=spoof, environ_base={"REMOTE_ADDR": "8.8.8.8"}).status_code == 403


@pytest.mark.parametrize("host, ok", [("macbook", True), ("MACBOOK:5007", True), ("localhost.evil.com", False), ("x.ts.net.evil.com", False),
                                      ("127.0.0.1.nip.io", False), ("", False), (None, False), ("[::1]", True), ("::1", True), ("a:b:c", False)])
def test_host_names(host, ok):
    assert server.host_allowed(host, {"macbook"}) is ok


@pytest.mark.parametrize("auth", ["", "Bearer", "Bearer ", f"bearer {TOKEN}", f"Bearer {TOKEN} ", f"Bearer {TOKEN}x", f"Bearer {TOKEN[:-1]}", "Bearer é"])
@pytest.mark.parametrize("path", ["/api/plays", "/api/tracks", "/api/reset", "/api/debug/sessions/a"])
def test_only_the_exact_token_is_accepted(client, auth, path):
    assert client.post(path, headers={"Authorization": auth}).status_code == 401


def test_token_and_networks_from_the_environment(tmp_path, monkeypatch):
    for k, v in {"MUSA_TOKEN": "env-token", "MUSA_DB": tmp_path / "e.db", "MUSA_ALLOW": "10.0.0.0/8", "MUSA_HOSTS": "Mini, "}.items():
        monkeypatch.setenv(k, str(v))
    client = server.create_app().test_client()
    assert client.post("/api/plays", json={"plays": []}, headers={"Authorization": "Bearer env-token"}).status_code == 200
    assert client.get("/api/stats", headers={"Host": "mini:1"}, environ_base={"REMOTE_ADDR": "10.1.2.3"}).status_code == 200
    assert client.get("/api/stats").status_code == 403


def test_other_methods_and_paths(client):
    for method, path, code in (("PUT", "/api/plays", 405), ("GET", "/api/reset", 405), ("GET", "/nope", 404), ("POST", "/", 405),
                               ("GET", "/static/%2e%2e/server.py", 404), ("OPTIONS", "/api/plays", 200)):
        assert client.open(path, method=method).status_code == code, (method, path)
        assert client.open(path, method=method, environ_base={"REMOTE_ADDR": "8.8.8.8"}).status_code == 403


# ---- Size limits and recorded sessions -------------------------------------
@pytest.mark.parametrize("length", [True, False], ids=["with a length", "chunked"])
def test_large_bodies_are_refused(client, monkeypatch, tmp_path, length):
    monkeypatch.setattr(server, "MAX_JSON_BYTES", 100)
    monkeypatch.setattr(server, "MAX_SESSION_BYTES", 100)
    import io
    for path in ("/api/plays", "/api/debug/sessions/a"):
        kwargs = {"data": b"x" * 101} if length else {
            "input_stream": io.BytesIO(b"x" * 101), "environ_overrides": {"wsgi.input_terminated": True, "CONTENT_LENGTH": ""}}
        assert client.post(path, headers=AUTH, **kwargs).status_code == 413
    assert not (ROOT / "debug-sessions").exists()


def test_session_edges(tmp_path, monkeypatch):
    folder = tmp_path / "s"
    client = server.create_app(db_path=tmp_path / "s.db", token=TOKEN, sessions_dir=folder).test_client()
    url, packed = "/api/debug/sessions/", {**AUTH, "X-Musa-Compression": "deflate"}
    assert client.post(url + "empty", headers=AUTH).json == {"stored": "empty", "bytes": 0, "lines": 0}
    assert client.post(url + "x" * 65, headers=AUTH).status_code == 400
    assert client.post(url + "bad", data=b"\xff\xff\xff", headers=packed).status_code == 400
    c = zlib.compressobj(wbits=-15)
    body = b"a\n" * 49 + b"bb"
    whole = c.compress(body) + c.flush()
    assert client.post(url + "cut", data=whole[:-2], headers=packed).status_code == 400
    monkeypatch.setattr(server, "MAX_SESSION_BYTES", 100)  # exactly at the limit
    assert client.post(url + "ok", data=whole, headers=packed).json == {"stored": "ok", "bytes": 100, "lines": 50}
    monkeypatch.undo()
    monkeypatch.setattr(gzip.GzipFile, "write", lambda *a: (_ for _ in ()).throw(OSError("disk full")))
    client.application.testing = False
    assert client.post(url + "ok", data=b"new", headers=AUTH).status_code == 500
    monkeypatch.undo()
    assert sorted(p.name for p in folder.iterdir()) == ["empty.jsonl.gz", "ok.jsonl.gz"]
    assert gzip.decompress((folder / "ok.jsonl.gz").read_bytes()) == body


def test_a_full_sessions_folder_says_so(tmp_path, monkeypatch):
    """Werkzeug has no exception for 507, so abort(507) raises
    LookupError and the answer is a 500 without the reason."""
    app = server.create_app(db_path=tmp_path / "s.db", token=TOKEN, sessions_dir=tmp_path / "s")
    app.testing = False
    monkeypatch.setattr(server, "MAX_SESSIONS_TOTAL", 10)
    res = app.test_client().post("/api/debug/sessions/a", data=b"x" * 400, headers=AUTH)
    assert res.status_code == 507 and "2 GB" in res.json["error"]


# ---- Small functions -------------------------------------------------------
def test_init_db_twice_keeps_the_data(tmp_path):
    db.init_db(tmp_path / "a.db")
    conn = db.connect(tmp_path / "a.db")
    db.ingest(conn, [play(1)], now=5.0)
    db.init_db(tmp_path / "a.db")
    assert tuple(conn.execute("SELECT id, received_at FROM listens").fetchone()) == ("play-0001", 5.0)
    conn.close()


def test_today_and_local_parts_at_midnight():
    assert db.local_today(datetime(2026, 6, 14, 20, 59, 59, tzinfo=timezone.utc)) == date(2026, 6, 14)
    assert db.local_today(datetime(2026, 6, 14, 21, 0, tzinfo=timezone.utc)) == date(2026, 6, 15)
    assert isinstance(db.local_today(), date)
    assert db.local_parts(datetime(2025, 10, 26, 0, 30, tzinfo=timezone.utc).timestamp()) == ("2025-10-26", 3, 7)
    assert db.local_parts(datetime(2025, 10, 26, 1, 30, tzinfo=timezone.utc).timestamp()) == ("2025-10-26", 3, 7)


def test_parameter_kinds_and_registration(tmp_path):
    db.init_db(tmp_path / "p.db")
    conn = db.connect(tmp_path / "p.db")
    try:
        @core.stat("edge-params", title="x", params={"flag": bool, "text": str, "need": int},
                   fields={"id": None, "own": {"type": "string"}}, returns="item")
        def f(q, need, flag=False, text="d"):
            return {"need": need, "flag": flag, "text": text}
        st = core.REGISTRY["edge-params"]
        run = lambda **a: core.run(st, conn, a, {}, sample.TODAY)["item"]
        assert run(need="3", flag="YES", text="a'b") == {"need": 3, "flag": True, "text": "a'b"}
        assert run(need="0", flag="0") == {"need": 0, "flag": False, "text": "d"}
        assert st.catalog()["params"]["flag"] == {"type": "boolean", "default": False}
        assert st.fields["own"] == {"type": "string"}
        with pytest.raises(core.ParamError, match="need is required"):
            run()
        with pytest.raises(ValueError, match="registered twice"):
            core.stat("edge-params", title="x", fields="id")(f)
        with pytest.raises(KeyError, match="nope"):
            core.stat("edge-other", title="x", fields="nope")(f)
    finally:
        core.REGISTRY.pop("edge-params", None)
        conn.close()
    with pytest.raises(core.ParamError):
        core.Query.bucket_sql("year")
    with pytest.raises(core.ParamError):
        taste.bucket_for(None, "year")


def test_small_maths():
    assert taste.entropy([], 3) == 0.0 and taste.entropy([1, 1], 2) == 1.0 and taste.entropy([5], 1) == 0.0
    assert taste.cosine({}, {"a": 1}) is None and taste.cosine({"a": 2}, {"a": 5}) == 1.0
    assert [taste.key_name(*a) for a in ((None, "MINOR"), ("Bb", "MAJOR"), ("F#", None), ("EFlat", "Minor"), ("C", ""))] == [
        "unknown", "B♭ major", "F♯", "E♭ minor", "C"]
    assert core.next_bucket(date(2024, 1, 31), "month") == date(2024, 2, 1)
    assert core.next_bucket(date(2025, 12, 1), "month") == date(2026, 1, 1)


# ---- Programs --------------------------------------------------------------
def test_running_server_py_uses_the_port(tmp_path, monkeypatch):
    seen = {}
    monkeypatch.setattr(flask.Flask, "run", lambda self, **k: seen.update(k))
    for k, v in {"MUSA_TOKEN": "x", "MUSA_DB": tmp_path / "m.db", "MUSA_PORT": "47999"}.items():
        monkeypatch.setenv(k, str(v))
    runpy.run_path(str(ROOT / "server.py"), run_name="__main__")
    assert seen == {"host": "0.0.0.0", "port": 47999, "threaded": True}


def sample_script(monkeypatch, *args):
    monkeypatch.setattr(sys, "argv", ["sample_data.py", *map(str, args)])
    runpy.run_path(str(ROOT / "scripts/sample_data.py"), run_name="__main__")


def test_sample_script_guards(tmp_path, monkeypatch):
    for args, message in ((("--db", tmp_path / "a.db", "--days", "0"), "at least 1"),
                          (("--db", ROOT / "scripts/../musa-stats.db"), "own database")):
        with pytest.raises(SystemExit, match=message):
            sample_script(monkeypatch, *args)
    assert not (ROOT / "musa-stats.db").exists()
    (tmp_path / "empty.db").touch()
    for _ in range(2):  # a file without tables, then one that holds sample plays
        sample_script(monkeypatch, "--db", tmp_path / "empty.db", "--days", "20", "--end", "2026-06-15")
    conn = db.connect(tmp_path / "empty.db")
    n = conn.execute("SELECT COUNT(*) FROM plays").fetchone()[0]
    assert n > 50 and n == conn.execute("SELECT COUNT(*) FROM plays WHERE id LIKE 'sample-%'").fetchone()[0]
    db.ingest(conn, [play(1)])
    conn.close()
    with pytest.raises(SystemExit, match="1 real plays"):
        sample_script(monkeypatch, "--db", tmp_path / "empty.db")


def test_a_backup_is_a_whole_database(tmp_path):
    db.init_db(tmp_path / "b.db")
    conn = db.connect(tmp_path / "b.db")
    db.ingest(conn, [play(i) for i in range(50)])
    path = db.backup(conn, tmp_path / "b")
    assert db.reset(conn) == 50 and db.reset(conn) == 0
    conn.close()
    shutil.copy(path, tmp_path / "b.db")
    conn = db.connect(tmp_path / "b.db")
    assert conn.execute("SELECT COUNT(*) FROM listens").fetchone()[0] == 50
    conn.close()
