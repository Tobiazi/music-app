import pytest

from tests.conftest import AUTH, TOKEN

PLAY = {"id": "play-access-1", "started_at": 1_781_500_000, "track_id": "1"}


def env(addr):
    return {"REMOTE_ADDR": addr}


@pytest.mark.parametrize("headers", [{}, {"Authorization": "Bearer wrong"}, {"Authorization": TOKEN},
                                     {"Authorization": f"Basic {TOKEN}"}])
def test_post_needs_the_token(client, headers):
    res = client.post("/api/plays", json={"plays": [PLAY]}, headers=headers)
    assert res.status_code == 401
    assert res.json == {"error": "missing or invalid token"}


def test_post_with_token_works_from_any_address(client):
    res = client.post("/api/plays", json={"plays": [PLAY]}, headers=AUTH, environ_base=env("203.0.113.9"))
    assert res.status_code == 200


@pytest.mark.parametrize("addr, allowed", [
    ("127.0.0.1", True),
    ("::1", True),
    ("192.168.1.1", True),
    ("192.168.1.254", True),
    ("::ffff:192.168.1.20", True),
    ("100.64.0.1", True),
    ("100.77.136.80", True),
    ("100.127.255.254", True),
    ("192.168.2.10", False),
    ("10.0.0.5", False),
    ("100.128.0.1", False),
    ("203.0.113.9", False),
    ("2001:db8::1", False),
])
@pytest.mark.parametrize("path", ["/", "/api/stats", "/api/stats/summary", "/api/plays",
                                  "/views/top-tracks", "/static/style.css"])
def test_reads_only_from_home_network_and_tailnet(client, addr, allowed, path):
    res = client.get(path, environ_base=env(addr))
    assert res.status_code == (200 if allowed else 403), (addr, path, res.status_code)


def test_reads_do_not_need_the_token(client):
    assert client.get("/api/stats/summary").status_code == 200


def test_health_answers_everyone(client):
    res = client.get("/health", environ_base=env("203.0.113.9"))
    assert res.status_code == 200 and res.json == {"ok": True}


def test_token_is_created_with_mode_0600(tmp_path, monkeypatch):
    import server

    monkeypatch.delenv("MUSA_TOKEN", raising=False)
    monkeypatch.setattr(server, "HERE", tmp_path)
    token = server.load_token()
    path = tmp_path / "token.txt"
    assert path.stat().st_mode & 0o777 == 0o600
    assert len(token) >= 40
    assert server.load_token() == token  # the second run reads the same token
