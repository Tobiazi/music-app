"""Fixes from the December 2026 review: backups, uploads, host names,
far-off dates, play errors and genres after a not_found lookup."""
import gzip
import sqlite3
import threading

from tests import sample
from tests.conftest import AUTH, post


def test_two_resets_in_one_second_keep_both_backups(sample_client, tmp_path):
    first = sample_client.post("/api/reset", headers=AUTH).json["backup"]
    second = sample_client.post("/api/reset", headers=AUTH).json["backup"]
    assert first != second
    kept = sqlite3.connect(tmp_path / "backups" / first)
    assert kept.execute("SELECT COUNT(*) FROM plays").fetchone()[0] == len(sample.plays())
    kept.close()


def test_reads_need_a_known_host_name(sample_client):
    assert sample_client.get("/api/plays", headers={"Host": "evil.example:5007"}).status_code == 403
    for host in ("192.168.1.72:5007", "localhost", "macbook:5007", "[::1]:5007", "macbook.tail1234.ts.net"):
        assert sample_client.get("/api/plays", headers={"Host": host}).status_code == 200, host


def test_far_off_dates_and_huge_numbers_are_refused(sample_client):
    for query in ("from=0001-01-01&to=2026-01-01", "from=2020-01-01&to=9999-12-31&bucket=month"):
        assert sample_client.get(f"/api/stats/summary?{query}").status_code == 400, query
    assert sample_client.get(f"/api/stats/skips?period=all&min_plays={10**20}").status_code == 400


def test_every_bad_play_is_named_in_the_error(client):
    good = sample.plays()[0]
    bad_plays = [
        {**good, "id": "bad-play-1", "started_at": float("inf")},
        {**good, "id": "bad-play-2", "ms_played": float("nan")},
        {**good, "id": "bad-play-3", "track": {**good["track"], "artists": ["x"]}},
        {**good, "id": "bad-play-4", "track": {**good["track"], "album": 5}},
    ]
    for bad in bad_plays:
        res = post(client, [good, bad])
        assert res.status_code == 400, (bad["id"], res.status_code)
        assert bad["id"] in res.json["error"]


def test_a_not_found_play_keeps_the_genres_found_before(client, tmp_path):
    good = sample.plays()[0]
    track_id = good["track"]["id"]
    res = client.post("/api/tracks", json={"tracks": [{"id": track_id, "genres": ["pop"], "detailsStatus": "complete"}]},
                      headers=AUTH)
    assert res.status_code == 200
    missing = {**good, "id": "later-play-1",
               "track": {**good["track"], "genres": [], "toneTags": [], "detailsStatus": "not_found"}}
    assert post(client, [missing]).status_code == 200
    stored = sqlite3.connect(tmp_path / "test.db")
    genres = [g for (g,) in stored.execute("SELECT genre FROM track_genres WHERE track_id = ?", (track_id,))]
    status = stored.execute("SELECT details_status FROM tracks WHERE id = ?", (track_id,)).fetchone()[0]
    stored.close()
    assert genres == ["pop"]
    assert status == "complete"


def test_parallel_uploads_of_one_session_leave_a_whole_file(tmp_path):
    from server import create_app
    app = create_app(db_path=tmp_path / "s.db", token="t" * 43, sessions_dir=tmp_path / "sessions")
    auth = {"Authorization": "Bearer " + "t" * 43}
    bodies = [(b'{"kind":"start"}\n' + bytes([65 + i]) * 3_000_000) for i in range(2)]
    codes = []

    def send(body):
        codes.append(app.test_client().post("/api/debug/sessions/same", data=body, headers=auth).status_code)

    threads = [threading.Thread(target=send, args=(b,)) for b in bodies]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert codes == [200, 200]
    stored = gzip.decompress((tmp_path / "sessions" / "same.jsonl.gz").read_bytes())
    assert stored in bodies
    assert not list((tmp_path / "sessions").glob(".*.part"))
