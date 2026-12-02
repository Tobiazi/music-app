import pytest

import server
from tests import sample

TOKEN = "test-token"
AUTH = {"Authorization": f"Bearer {TOKEN}"}


@pytest.fixture
def app(tmp_path):
    return server.create_app(db_path=tmp_path / "test.db", token=TOKEN, today=lambda: sample.TODAY)


@pytest.fixture
def client(app):
    # The test client sends requests from 127.0.0.1 unless a test says otherwise.
    return app.test_client()


@pytest.fixture
def sample_client(client):
    res = client.post("/api/plays", json={"plays": sample.plays()}, headers=AUTH)
    assert res.status_code == 200, res.json
    return client


def post(client, plays, **kwargs):
    return client.post("/api/plays", json={"plays": plays}, headers=AUTH, **kwargs)
