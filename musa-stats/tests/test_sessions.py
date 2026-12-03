import gzip
import zlib

import pytest

from server import create_app

TOKEN = "t" * 43
AUTH = {"Authorization": f"Bearer {TOKEN}"}


@pytest.fixture
def setup(tmp_path):
    app = create_app(db_path=tmp_path / "s.db", token=TOKEN, sessions_dir=tmp_path / "sessions")
    return app.test_client(), tmp_path / "sessions"


def test_a_session_is_stored_gzipped(setup):
    client, folder = setup
    body = b'{"kind":"start"}\n{"kind":"tap","x":10,"y":20}\n'
    res = client.post("/api/debug/sessions/2026-12-03_1", data=body, headers=AUTH)
    assert res.status_code == 200
    assert res.json == {"stored": "2026-12-03_1", "bytes": len(body), "lines": 2}
    assert gzip.decompress((folder / "2026-12-03_1.jsonl.gz").read_bytes()) == body


def test_deflate_bodies_are_unpacked_and_resending_replaces(setup):
    client, folder = setup
    client.post("/api/debug/sessions/a", data=b"old\n", headers=AUTH)
    packer = zlib.compressobj(wbits=-15)
    packed = packer.compress(b"new\nlines\n") + packer.flush()
    res = client.post("/api/debug/sessions/a", data=packed, headers={**AUTH, "X-Musa-Compression": "deflate"})
    assert res.json["lines"] == 2
    assert gzip.decompress((folder / "a.jsonl.gz").read_bytes()) == b"new\nlines\n"


def test_sessions_need_the_token_and_a_safe_id(setup):
    client, folder = setup
    assert client.post("/api/debug/sessions/a", data=b"x").status_code == 401
    assert client.post("/api/debug/sessions/a.b", data=b"x", headers=AUTH).status_code == 400
    assert client.post("/api/debug/sessions/a", data=b"x", headers={**AUTH, "X-Musa-Compression": "deflate"}).status_code == 400
    assert not folder.exists() or not list(folder.iterdir())
