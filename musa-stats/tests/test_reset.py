from tests.conftest import AUTH


def test_reset_needs_the_token(sample_client):
    res = sample_client.post("/api/reset")
    assert res.status_code == 401
    assert sample_client.get("/api/stats/summary?period=all").json["item"]["plays"] > 0


def test_reset_needs_a_home_address(sample_client):
    res = sample_client.post("/api/reset", headers=AUTH, environ_base={"REMOTE_ADDR": "203.0.113.9"})
    assert res.status_code == 403


def test_reset_deletes_plays_and_keeps_a_backup(sample_client, tmp_path):
    before = sample_client.get("/api/stats/summary?period=all").json["item"]["plays"]
    res = sample_client.post("/api/reset", headers=AUTH)
    assert res.status_code == 200
    assert res.json["deleted"] >= before
    backup = tmp_path / "backups" / res.json["backup"]
    assert backup.exists()
    summary = sample_client.get("/api/stats/summary?period=all").json["item"]
    assert summary["plays"] == 0
    assert summary["listens"] == 0
    assert sample_client.get("/api/stats/top-tracks?period=all").json["items"] == []
