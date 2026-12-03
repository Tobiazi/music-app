"""Every stats endpoint against the fixed history in tests/sample.py.

A new endpoint gets a test by adding lines to CASES: the endpoint with its
query string, a path into the JSON response, and the expected value. A path
is dot-separated keys and list indexes; "items.#" is the length of items.
"""
from pathlib import Path

import pytest

import server
import stats
from stats.core import COUNT_MODES
from tests import sample

CASES = [
    # summary: this week against the week before
    ("summary?period=7d", "period", {"name": "7d", "from": "2026-06-09", "to": "2026-06-15", "days": 7,
                                     "tz": "Europe/Helsinki", "count": "listens",
                                     "previous": {"from": "2026-06-02", "to": "2026-06-08"}}),
    ("summary?period=7d", "item.listens", 8),
    ("summary?period=7d", "item.plays", 11),
    ("summary?period=7d", "item.skips", 3),
    ("summary?period=7d", "item.skip_rate", 0.273),
    ("summary?period=7d", "item.minutes", 24.5),
    ("summary?period=7d", "item.tracks", 5),
    ("summary?period=7d", "item.artists", 3),
    ("summary?period=7d", "item.albums", 2),
    ("summary?period=7d", "item.active_days", 5),
    ("summary?period=7d", "item.minutes_per_day", 3.5),
    ("summary?period=7d", "item.previous", {"listens": 2, "minutes": 5.8, "tracks": 2, "artists": 1, "albums": 1,
                                            "plays": 3, "skips": 1, "skip_rate": 0.333, "active_days": 1,
                                            "minutes_per_day": 0.8}),
    ("summary?period=7d&count=all", "item.tracks", 6),
    ("summary?period=year", "item.listens", 13),
    ("summary?period=year", "item.previous.listens", 1),
    ("summary?period=all", "period.from", "2025-12-31"),
    ("summary?period=all", "item.previous", None),
    ("summary?period=all", "item.listens", 14),
    ("summary?from=2026-06-14&to=2026-06-14", "item.listens", 2),
    ("summary?from=2026-01-01&to=2026-01-01", "item.listens", 1),
    ("summary?from=2026-03-29&to=2026-03-29", "item.listens", 1),
    # top lists
    ("top-tracks?period=7d", "kind", "track"),
    ("top-tracks?period=7d", "items.#", 5),
    ("top-tracks?period=7d", "items.0", {
        "id": "t1", "title": "Dawn", "version": None, "artist_names": ["Aurora Lane"], "album_id": "al1",
        "album_title": "First Light", "image": "https://img.example/al1.jpg", "listens": 2, "minutes": 6.7,
        "first_played": "2026-06-10", "last_played": "2026-06-15",
        "series": [{"t": "2026-06-09", "listens": 0}, {"t": "2026-06-10", "listens": 1},
                   {"t": "2026-06-11", "listens": 0}, {"t": "2026-06-12", "listens": 0},
                   {"t": "2026-06-13", "listens": 0}, {"t": "2026-06-14", "listens": 0},
                   {"t": "2026-06-15", "listens": 1}]}),
    ("top-tracks?period=7d", "series_bucket", "day"),
    ("top-tracks?period=7d", "items.1.id", "t3"),
    ("top-tracks?period=7d", "items.2.version", "Live"),
    ("top-tracks?period=7d&by=minutes", "items.1.id", "t4"),
    ("top-tracks?period=7d&limit=1", "items.#", 1),
    ("top-tracks?period=7d", "items.3", {
        "id": "6000", "title": "6000", "version": None, "artist_names": None, "album_id": None,
        "album_title": None, "image": None, "listens": 1, "minutes": 3.3, "first_played": "2026-06-12",
        "last_played": "2026-06-12", "series": [{"t": f"2026-06-{d:02d}", "listens": int(d == 12)}
                                                 for d in range(9, 16)]}),
    ("top-tracks?period=365d", "series_bucket", "week"),
    ("top-tracks?period=all", "series_bucket", "week"),
    ("top-artists?period=7d", "items.#", 3),
    ("top-artists?period=7d", "items.0.id", "a1"),
    ("top-artists?period=7d", "items.0.name", "Aurora Lane"),
    ("top-artists?period=7d", "items.0.image", "https://img.example/a1.jpg"),
    ("top-artists?period=7d", "items.0.listens", 4),
    ("top-artists?period=7d", "items.1.listens", 3),
    ("top-artists?period=7d", "items.2.id", "a3"),
    ("top-albums?period=7d", "items.#", 2),
    ("top-albums?period=7d", "items.0.title", "First Light"),
    ("top-albums?period=7d", "items.0.listens", 4),
    ("top-albums?period=7d", "items.1.artist_names", ["Brass Owls"]),
    ("top-albums?period=7d", "items.1.release_date", "2022-10-10"),
    # trends against the previous 7 days
    ("trends?period=7d&group=artists", "kind", "artist"),
    ("trends?period=7d&group=artists", "items.#", 3),
    ("trends?period=7d&group=artists", "items.0.id", "a2"),
    ("trends?period=7d&group=artists", "items.0.change", 3),
    ("trends?period=7d&group=artists", "items.0.change_pct", None),
    ("trends?period=7d&group=artists", "items.1.id", "a1"),
    ("trends?period=7d&group=artists", "items.1.previous_listens", 2),
    ("trends?period=7d&group=artists", "items.1.change_pct", 100.0),
    ("trends?period=7d&group=artists", "items.1.series.#", 14),
    ("trends?period=7d&group=artists&direction=falling", "items", []),
    ("trends?from=2026-06-02&to=2026-06-08&group=tracks&direction=falling", "items", []),
    ("trends?from=2026-06-09&to=2026-06-15&group=tracks&direction=falling", "items.#", 1),
    ("trends?from=2026-06-09&to=2026-06-15&group=tracks&direction=falling", "items.0.id", "t2"),
    ("trends?from=2026-06-09&to=2026-06-15&group=tracks&direction=falling", "items.0.change", -1),
    ("trends?period=all", "items", []),
    # timeline
    ("timeline?period=7d", "bucket", "day"),
    ("timeline?period=7d", "items.#", 7),
    ("timeline?period=7d", "items.6", {"t": "2026-06-15", "listens": 2, "minutes": 4.8, "plays": 3, "skips": 1}),
    ("timeline?period=7d", "items.0", {"t": "2026-06-09", "listens": 0, "minutes": 0.0, "plays": 0, "skips": 0}),
    ("timeline?period=7d&count=all", "items.6.listens", 3),
    ("timeline?period=30d&bucket=week", "items.#", 6),
    ("timeline?period=30d&bucket=week", "items.0.t", "2026-05-11"),
    ("timeline?period=30d&bucket=week", "items.1", {"t": "2026-05-18", "listens": 1, "minutes": 5.0,
                                                    "plays": 2, "skips": 1}),
    ("timeline?period=30d&bucket=week", "items.4.listens", 6),
    ("timeline?period=year&bucket=month", "items.#", 6),
    ("timeline?period=year&bucket=month", "items.0.listens", 1),
    ("timeline?period=year&bucket=month", "items.2.listens", 1),
    ("timeline?period=year&bucket=month", "items.5.listens", 10),
    ("timeline?period=year", "bucket", "week"),
    # heatmap
    ("heatmap?period=7d", "items.#", 168),
    ("heatmap?period=7d", "items.8", {"weekday": 1, "hour": 8, "listens": 2, "minutes": 4.8}),
    ("heatmap?period=7d", "items.167", {"weekday": 7, "hour": 23, "listens": 1, "minutes": 4.0}),
    ("heatmap?period=all", "items.146.listens", 1),  # Sunday 02:00, the DST night
    # skips
    ("skips?period=30d", "kind", "track"),
    ("skips?period=30d", "items.#", 3),
    ("skips?period=30d", "items.0", {"id": "t1", "title": "Dawn", "version": None, "artist_names": ["Aurora Lane"],
                                     "album_id": "al1", "album_title": "First Light",
                                     "image": "https://img.example/al1.jpg", "plays": 5, "skips": 2,
                                     "listens": 3, "skip_rate": 0.4}),
    ("skips?period=30d", "items.1.id", "t2"),
    ("skips?period=30d", "items.2.id", "t3"),
    ("skips?period=30d&min_plays=1", "items.#", 4),
    ("skips?period=30d&group=artists", "items.0.id", "a2"),
    ("skips?period=30d&group=artists", "items.0.skip_rate", 0.4),
    ("skips?period=30d&group=artists", "items.1.skip_rate", 0.3),
    ("skip-positions?period=all", "items.#", 10),
    ("skip-positions?period=all", "items.1", {"from_pct": 10, "to_pct": 20, "skips": 2, "share": 0.4}),
    ("skip-positions?period=all", "items.2.skips", 1),
    ("skip-positions?period=all", "items.3.skips", 2),
    ("skip-positions?period=all", "items.0.skips", 0),
    # discovery counts first listens ever, so t3 from 2025 is not new in 2026
    ("discovery?period=year&bucket=month", "items.#", 6),
    ("discovery?period=year&bucket=month", "items.0", {"t": "2026-01-01", "new_tracks": 0, "new_artists": 0,
                                                       "new_albums": 0}),
    ("discovery?period=year&bucket=month", "items.2", {"t": "2026-03-01", "new_tracks": 1, "new_artists": 1,
                                                       "new_albums": 1}),
    ("discovery?period=year&bucket=month", "items.4.new_tracks", 1),
    ("discovery?period=year&bucket=month", "items.5", {"t": "2026-06-01", "new_tracks": 3, "new_artists": 1,
                                                       "new_albums": 0}),
    # streaks
    ("streaks?period=all", "item", {"current_days": 4, "current_start": "2026-06-12", "longest_days": 4,
                                    "longest_start": "2026-06-12", "longest_end": "2026-06-15",
                                    "active_days": 10, "days": 167}),
    ("streaks?from=2025-12-01&to=2026-01-31", "item.longest_days", 2),
    ("streaks?from=2025-12-01&to=2026-01-31", "item.longest_start", "2025-12-31"),
    ("streaks?from=2025-12-01&to=2026-01-31", "item.current_days", 4),
    # breakdown
    ("breakdown?period=7d", "items", [
        {"value": "LOSSLESS", "listens": 6, "minutes": 19.2, "share": 0.75},
        {"value": "HIGH", "listens": 2, "minutes": 5.3, "share": 0.25}]),
    ("breakdown?period=7d&by=context_type", "items.0", {"value": "playlist", "listens": 6, "minutes": 17.8,
                                                        "share": 0.75}),
    ("breakdown?period=7d&by=network", "items", [{"value": "unknown", "listens": 8, "minutes": 24.5, "share": 1.0}]),
    ("breakdown?period=7d&by=end_reason&count=all", "items.#", 4),
    # item detail, all time by default
    ("track/t1", "period.name", "all"),
    ("track/t1", "kind", "track"),
    ("track/t1", "item.title", "Dawn"),
    ("track/t1", "item.listens", 4),
    ("track/t1", "item.plays", 6),
    ("track/t1", "item.skips", 2),
    ("track/t1", "item.skip_rate", 0.333),
    ("track/t1", "item.minutes", 13.3),
    ("track/t1", "item.first_played", "2026-03-29"),
    ("track/t1", "item.last_played", "2026-06-15"),
    ("track/t1", "item.active_days", 4),
    ("track/t1", "bucket", "week"),
    ("track/t1?period=7d", "item.listens", 2),
    ("track/t1?period=7d", "item.timeline.#", 7),
    ("track/t1?period=7d", "item.timeline.1", {"t": "2026-06-10", "listens": 1, "minutes": 3.3, "skips": 0}),
    ("track/t1?period=7d", "item.timeline.4", {"t": "2026-06-13", "listens": 0, "minutes": 0.0, "skips": 2}),
    ("track/6000", "item.title", "6000"),
    ("track/6000", "item.listens", 1),
    ("artist/a1", "item.name", "Aurora Lane"),
    ("artist/a1", "item.listens", 8),
    ("artist/a1", "item.plays", 11),
    ("artist/a1", "item.skips", 3),
    ("artist/a1", "item.top_tracks", [{"id": "t1", "title": "Dawn", "listens": 4, "minutes": 13.3},
                                      {"id": "t2", "title": "Noon", "listens": 2, "minutes": 7.5},
                                      {"id": "t4", "title": "Duet", "listens": 2, "minutes": 6.0}]),
    ("album/al2", "item.title", "Night Shift"),
    ("album/al2", "item.listens", 5),
    ("album/al2", "item.first_played", "2025-12-31"),
    # play dates
    ("track/t3/dates", "items", [{"date": "2025-12-31", "listens": 1, "minutes": 3.0},
                                 {"date": "2026-01-01", "listens": 1, "minutes": 3.0},
                                 {"date": "2026-06-13", "listens": 1, "minutes": 3.0},
                                 {"date": "2026-06-15", "listens": 1, "minutes": 1.5}]),
    ("track/t3/dates?period=7d", "items.#", 2),
    ("track/t3/dates?count=all", "items.#", 5),
    ("artist/a3/dates", "items", [{"date": "2026-06-10", "listens": 1, "minutes": 2.0},
                                  {"date": "2026-06-14", "listens": 1, "minutes": 4.0}]),
    ("album/al1/dates", "items.#", 6),
]


def dig(body, path):
    for key in path.split("."):
        if key == "#":
            return len(body)
        body = body[int(key)] if isinstance(body, list) else body[key]
    return body


@pytest.mark.parametrize("endpoint, path, expected", CASES, ids=[f"{e} {p}" for e, p, _ in CASES])
def test_endpoint(sample_client, endpoint, path, expected):
    res = sample_client.get(f"/api/stats/{endpoint}")
    assert res.status_code == 200, res.json
    assert dig(res.json, path) == expected


@pytest.mark.parametrize("endpoint", ["track/nope", "artist/nope/dates", "album/t1"])
def test_unknown_items_give_404(sample_client, endpoint):
    res = sample_client.get(f"/api/stats/{endpoint}")
    assert res.status_code == 404
    assert "no " in res.json["error"]


def test_unknown_endpoint_gives_404(client):
    assert client.get("/api/stats/nope").status_code == 404


# ---- The catalog -------------------------------------------------------

def requests_for(st):
    """One request per endpoint and choice value, with a sample id for path parameters."""
    ids = {"track": "t1", "artist": "a1", "album": "al1"}
    path = st.name.replace("<id>", ids.get(st.kind, "t1"))
    out = [path]
    for name, spec in st.params.items():
        if isinstance(spec, (list, tuple)):
            out += [f"{path}?{name}={value}" for value in spec]
    return out + [f"{path}?count={c}&period=all" for c in COUNT_MODES]


ALL_REQUESTS = [(st.name, url) for st in stats.REGISTRY.values() for url in requests_for(st)]


@pytest.mark.parametrize("name, url", ALL_REQUESTS, ids=[u for _, u in ALL_REQUESTS])
def test_every_endpoint_returns_only_its_declared_fields(sample_client, name, url):
    st = stats.REGISTRY[name]
    res = sample_client.get(f"/api/stats/{url}")
    assert res.status_code == 200, res.json
    body = res.json
    assert body["period"]["tz"] == "Europe/Helsinki"
    rows = body["items"] if st.returns == "items" else [body["item"]]
    assert isinstance(rows, list)
    for row in rows:
        extra = set(row) - set(st.fields)
        assert not extra, f"{name} returns fields missing from its declaration: {extra}"
        for key, spec in st.fields.items():
            if spec["type"] == "array" and "items" in spec and row.get(key):
                assert set(row[key][0]) <= set(spec["items"]), key
    if name == "summary" and body["item"]["previous"]:
        assert set(body["item"]["previous"]) <= set(st.fields)


def test_catalog_lists_every_endpoint_with_fields_and_params(client):
    body = client.get("/api/stats").json
    names = [e["name"] for e in body["endpoints"]]
    assert names == list(stats.REGISTRY)
    expected = {"summary", "timeline", "heatmap", "streaks", "discovery", "breakdown", "top-tracks",
                "top-artists", "top-albums", "trends", "skips", "skip-positions",
                "track/<id>", "artist/<id>", "album/<id>",
                "track/<id>/dates", "artist/<id>/dates", "album/<id>/dates"}
    assert expected <= set(names)
    assert names[0] == "summary"
    top = next(e for e in body["endpoints"] if e["name"] == "top-tracks")
    assert top["params"]["by"] == {"type": "string", "choices": ["listens", "minutes"], "default": "listens"}
    assert top["params"]["limit"] == {"type": "integer", "default": 20}
    assert top["fields"]["minutes"]["unit"] == "minutes"
    assert top["fields"]["listens"]["type"] == "integer"
    assert top["views"][0]["type"] == "BarList"
    assert top["path"] == "/api/stats/top-tracks"
    assert set(body["shared_params"]) == {"period", "from", "to", "count"}
    for endpoint in body["endpoints"]:
        assert endpoint["title"] and endpoint["description"], endpoint["name"]
        for field in endpoint["fields"].values():
            assert field["type"]


def test_every_view_type_has_a_script_and_draws_declared_fields():
    scripts = {p.stem for p in (Path(server.HERE) / "static" / "views").glob("*.js")}
    for st in stats.REGISTRY.values():
        for view in st.views:
            spec = view.to_json()
            assert spec["type"] in scripts, spec
            fields = set(st.fields)
            if "field" in spec:
                fields = set(st.fields[spec["field"]]["items"])
            if "series" in spec:
                assert spec["series"] in fields, (st.name, "series")
                fields = set(st.fields[spec["series"]]["items"])
            for option in ("label", "sub", "value", "image", "spark", "x", "x2", "y", "date"):
                for name in [spec[option]] if isinstance(spec.get(option), str) else spec.get(option) or []:
                    assert name in fields, (st.name, option, name)
            for name in spec.get("fields", []):
                assert name in fields, (st.name, name)


def test_a_new_endpoint_is_one_decorated_function(tmp_path):
    @stats.stat("test-longest-plays", title="Longest plays", params={"limit": int},
                fields={"id": None, "minutes": None}, view=stats.BarList(label="id", value="minutes"))
    def longest(q, limit=3):
        """The plays with the most minutes."""
        return q.rows(f"""SELECT p.track_id AS id, ROUND(p.ms_played / 60000.0, 1) AS minutes
                          FROM {q.plays} p WHERE {q.where} ORDER BY p.ms_played DESC, p.id LIMIT ?""", limit)

    try:
        app = server.create_app(db_path=tmp_path / "x.db", token="t", today=lambda: sample.TODAY)
        client = app.test_client()
        client.post("/api/plays", json={"plays": sample.plays()}, headers={"Authorization": "Bearer t"})
        res = client.get("/api/stats/test-longest-plays?period=7d&limit=2").json
        assert res["items"] == [{"id": "t4", "minutes": 4.0}, {"id": "t5", "minutes": 4.0}]
        entry = next(e for e in client.get("/api/stats").json["endpoints"] if e["name"] == "test-longest-plays")
        assert entry["description"] == "The plays with the most minutes."
        assert entry["fields"]["minutes"]["unit"] == "minutes"
        assert client.get("/views/test-longest-plays").status_code == 200
    finally:
        del stats.REGISTRY["test-longest-plays"]


def test_unknown_field_names_are_caught_at_registration():
    with pytest.raises(KeyError, match="fields.py"):
        stats.stat("test-bad", title="Bad", fields="listens no_such_field")(lambda q: [])
    assert "test-bad" not in stats.REGISTRY


# ---- Pages -------------------------------------------------------------

def test_stats_page_loads_every_view_script(client):
    html = client.get("/").get_data(as_text=True)
    for script in (Path(server.HERE) / "static" / "views").glob("*.js"):
        assert f"/static/views/{script.name}" in html
    assert "/static/app.js" in html


@pytest.mark.parametrize("path", ["/views/summary", "/views/top-tracks?by=minutes", "/views/track/t1",
                                  "/views/artist/a1/dates"])
def test_view_pages(sample_client, path):
    res = sample_client.get(path)
    assert res.status_code == 200
    assert '<script id="stat" type="application/json">' in res.get_data(as_text=True)


@pytest.mark.parametrize("path", ["/static/musa.js", "/static/app.js", "/static/style.css"])
def test_static_files(client, path):
    assert client.get(path).status_code == 200
