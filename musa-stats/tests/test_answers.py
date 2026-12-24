"""Answers that are kept until the database or the date changes."""
import gzip
import shutil
import sqlite3
from datetime import date

import pytest

import db
import server
import stats
from tests import sample
from tests.conftest import AUTH, TOKEN, post


@pytest.fixture
def counted(monkeypatch):
    """Counts how many answers are worked out."""
    calls = []
    run = stats.run
    monkeypatch.setattr(stats, "run", lambda st, *args: calls.append(st.name) or run(st, *args))
    return calls


def listens(client, query="period=all"):
    return client.get(f"/api/stats/summary?{query}").json["item"]["listens"]


def test_the_same_question_is_worked_out_once(sample_client, counted):
    first = sample_client.get("/api/stats/summary?period=30d")
    second = sample_client.get("/api/stats/summary?period=30d")
    assert first.data == second.data and first.headers == second.headers
    assert counted == ["summary"]
    # Every other parameter, path and order of repeated ones is another question.
    sample_client.get("/api/stats/summary?period=7d")
    sample_client.get("/api/stats/timeline?period=30d")
    one = sample_client.get("/api/stats/top-tracks?limit=1&limit=2").json["items"]
    two = sample_client.get("/api/stats/top-tracks?limit=2&limit=1").json["items"]
    assert (len(one), len(two)) == (1, 2)
    assert len(counted) == 5


def test_errors_are_not_kept(sample_client, counted):
    for _ in range(2):
        assert sample_client.get("/api/stats/summary?period=x").status_code == 400
        assert sample_client.get("/api/stats/track/nope").status_code == 404
    assert len(counted) == 4


def test_a_new_play_details_and_a_reset_change_the_answer(sample_client, counted):
    before = listens(sample_client)
    play = {"id": "another-play", "started_at": sample.timestamp("2026-06-15 09:00"), "track_id": "t1",
            "ms_played": 200_000, "duration_ms": 200_000}
    post(sample_client, [play])
    assert listens(sample_client) == before + 1
    assert sample_client.get("/api/stats/top-genres?period=all").json["items"] == []
    sample_client.post("/api/tracks", json={"tracks": [{"id": "t1", "genres": ["pop"]}]}, headers=AUTH)
    assert sample_client.get("/api/stats/top-genres?period=all").json["items"][0]["genre"] == "pop"
    sample_client.post("/api/reset", headers=AUTH)
    assert listens(sample_client) == 0


def test_another_process_and_a_restored_backup_change_the_answer(tmp_path):
    path = tmp_path / "test.db"
    client = server.create_app(path, TOKEN, today=lambda: sample.TODAY).test_client()
    post(client, sample.plays())
    full = listens(client)
    with sqlite3.connect(path) as other:
        other.execute("DELETE FROM plays WHERE id = 'sample-p01'")
    other.close()
    assert listens(client) == full - 1
    empty = tmp_path / "empty.db"
    db.init_db(empty)
    for name in ("test.db-wal", "test.db-shm"):
        (tmp_path / name).unlink(missing_ok=True)
    shutil.move(empty, path)
    assert listens(client) == 0


def test_the_answer_changes_at_midnight(tmp_path):
    day = [date(2026, 6, 15)]
    client = server.create_app(tmp_path / "test.db", TOKEN, today=lambda: day[0]).test_client()
    post(client, sample.plays())
    assert client.get("/api/stats/summary?period=7d").json["period"]["to"] == "2026-06-15"
    day[0] = date(2026, 6, 16)
    assert client.get("/api/stats/summary?period=7d").json["period"]["to"] == "2026-06-16"
    assert client.get("/api/stats/summary?from=2026-06-01").json["period"]["to"] == "2026-06-16"


def test_a_write_during_the_work_leaves_no_old_answer(sample_client, monkeypatch, app):
    run = stats.run
    play = {"id": "another-play", "started_at": sample.timestamp("2026-06-15 09:00"), "track_id": "t1",
            "ms_played": 200_000, "duration_ms": 200_000}

    def slow(*args):
        body = run(*args)
        post(app.test_client(), [play])
        return body

    monkeypatch.setattr(stats, "run", slow)
    old = listens(sample_client)
    monkeypatch.setattr(stats, "run", run)
    assert listens(sample_client) == old + 1


def test_access_is_checked_for_kept_answers(sample_client):
    listens(sample_client)
    assert sample_client.get("/api/stats/summary?period=all", environ_base={"REMOTE_ADDR": "8.8.8.8"}).status_code == 403


def test_gzip_only_for_clients_that_take_it(sample_client):
    plain = sample_client.get("/api/stats/heatmap")
    packed = sample_client.get("/api/stats/heatmap", headers={"Accept-Encoding": "gzip, deflate"})
    assert "Content-Encoding" not in plain.headers
    assert packed.headers["Content-Encoding"] == "gzip" and gzip.decompress(packed.data) == plain.data
    assert len(packed.data) < len(plain.data) / 5
