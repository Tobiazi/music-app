import random
import sys
from datetime import date

import pytest

import db
from scripts import sample_data


def run(monkeypatch, path, *args):
    monkeypatch.setattr(sys, "argv", ["sample_data.py", "--db", str(path), *args])
    sample_data.main()


def test_generates_plays_that_ingest_cleanly(tmp_path, monkeypatch):
    path = tmp_path / "sample.db"
    run(monkeypatch, path, "--days", "20", "--end", "2026-06-15")
    conn = db.connect(path)
    n, real, first, last = conn.execute(
        "SELECT COUNT(*), SUM(id NOT LIKE 'sample-%'), MIN(local_date), MAX(local_date) FROM plays").fetchone()
    listens = conn.execute("SELECT COUNT(*) FROM listens").fetchone()[0]
    conn.close()
    assert n > 100 and real == 0
    assert "2026-05-27" <= first and last <= "2026-06-15"
    assert 0.6 < listens / n < 0.95


def test_refuses_a_database_with_real_plays(tmp_path, monkeypatch):
    path = tmp_path / "real.db"
    db.init_db(path)
    conn = db.connect(path)
    db.ingest(conn, [{"id": "real-play-0001", "started_at": 1_781_500_000, "track_id": "1"}])
    conn.close()
    with pytest.raises(SystemExit, match="Refusing"):
        run(monkeypatch, path, "--days", "5")


def test_same_seed_gives_same_plays():
    a = sample_data.generate(random.Random(1), 5, date(2026, 6, 15))
    b = sample_data.generate(random.Random(1), 5, date(2026, 6, 15))
    assert a == b
