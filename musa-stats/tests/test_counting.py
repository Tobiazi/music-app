"""The counting rules, checked through the all_plays view every stat reads."""
import pytest

import db
from tests.conftest import post

CASES = [
    # ms_played, duration_ms, end_reason, is_listen, is_skip
    (29_999, 200_000, "finished", False, False),   # under 30 s, not skipped
    (29_999, 50_000, "skipped_next", False, True),  # over half but under 30 s
    (30_000, 60_000, "finished", True, False),     # 30 s and exactly half
    (30_000, 60_001, "skipped_next", False, True),  # 30 s, a hair under half
    (30_000, 59_000, "skipped_next", True, False),  # over half: skipped, but a listen
    (100_000, 200_000, "skipped_next", True, False),  # exactly half counts
    (99_999, 200_000, "skipped_next", False, True),
    (99_999, 200_000, "skipped_prev", False, True),
    (99_999, 200_000, "stopped", False, False),    # stopped early is neither
    (99_999, 200_000, "error", False, False),
    (240_000, 600_000, "stopped", True, False),    # 4 minutes of a long track
    (239_999, 600_000, "skipped_next", False, True),
    (40_000, None, "finished", True, False),       # unknown length: only the 30 s limit
    (40_000, None, "skipped_next", True, False),
    (20_000, None, "skipped_next", False, True),
    (25_000, 20_000, "finished", False, False),    # a 20 s track never counts
    (0, 200_000, "skipped_next", False, True),
    (None, 200_000, "skipped_next", False, True),
    (None, 200_000, None, False, False),
]


@pytest.mark.parametrize("ms, duration, reason, listen, skip", CASES)
def test_counting_rules(client, tmp_path, ms, duration, reason, listen, skip):
    play = {"id": "play-count-1", "started_at": 1_781_500_000, "track_id": "1",
            "ms_played": ms, "duration_ms": duration, "end_reason": reason}
    assert post(client, [play]).status_code == 200
    conn = db.connect(tmp_path / "test.db")
    row = conn.execute("SELECT is_listen, is_skip FROM all_plays").fetchone()
    in_listens = conn.execute("SELECT COUNT(*) FROM listens").fetchone()[0]
    conn.close()
    assert (bool(row["is_listen"]), bool(row["is_skip"])) == (listen, skip)
    assert in_listens == int(listen)


def test_count_all_uses_every_play(sample_client):
    listens = sample_client.get("/api/stats/summary?period=7d").json["item"]
    every = sample_client.get("/api/stats/summary?period=7d&count=all").json["item"]
    assert listens["listens"] == 8 and every["listens"] == 11
    assert every["plays"] == listens["plays"] == 11
    assert every["minutes"] == 27.2 and listens["minutes"] == 24.5


def test_skip_stats_ignore_count_all(sample_client):
    a = sample_client.get("/api/stats/skips?period=30d").json
    b = sample_client.get("/api/stats/skips?period=30d&count=all").json
    assert a == b
    assert a["period"]["count"] == "all"
