"""Period resolution, local dates around midnight and DST, and zero-filling."""
from datetime import date, datetime, timezone

import pytest

import db
from stats.core import ParamError, Period, Query, resolve_period
from tests.conftest import post

TODAY = date(2026, 6, 15)
EARLIEST = date(2025, 12, 31)


def utc(*args):
    return datetime(*args, tzinfo=timezone.utc).timestamp()


@pytest.mark.parametrize("args, start, end, previous", [
    ({}, "2026-05-17", "2026-06-15", ("2026-04-17", "2026-05-16")),
    ({"period": "7d"}, "2026-06-09", "2026-06-15", ("2026-06-02", "2026-06-08")),
    ({"period": "30d"}, "2026-05-17", "2026-06-15", ("2026-04-17", "2026-05-16")),
    ({"period": "90d"}, "2026-03-18", "2026-06-15", ("2025-12-18", "2026-03-17")),
    ({"period": "365d"}, "2025-06-16", "2026-06-15", ("2024-06-16", "2025-06-15")),
    ({"period": "year"}, "2026-01-01", "2026-06-15", ("2025-07-19", "2025-12-31")),
    ({"period": "all"}, "2025-12-31", "2026-06-15", None),
    ({"from": "2026-06-01", "to": "2026-06-10"}, "2026-06-01", "2026-06-10", ("2026-05-22", "2026-05-31")),
    ({"from": "2026-06-14", "to": "2026-06-14"}, "2026-06-14", "2026-06-14", ("2026-06-13", "2026-06-13")),
    ({"from": "2026-06-01"}, "2026-06-01", "2026-06-15", ("2026-05-17", "2026-05-31")),
    ({"to": "2026-01-31"}, "2025-12-31", "2026-01-31", ("2025-11-29", "2025-12-30")),
])
def test_resolve_period(args, start, end, previous):
    p = resolve_period(args, TODAY, EARLIEST)
    assert (p.start.isoformat(), p.end.isoformat()) == (start, end)
    assert (tuple(d.isoformat() for d in p.previous) if p.previous else None) == previous
    if p.previous:
        assert (p.previous[1] - p.previous[0]).days + 1 == p.days


def test_year_on_new_years_day_is_one_day():
    p = resolve_period({"period": "year"}, date(2027, 1, 1), EARLIEST)
    assert (p.start, p.end, p.days) == (date(2027, 1, 1), date(2027, 1, 1), 1)


def test_all_without_plays_is_today():
    p = resolve_period({"period": "all"}, TODAY, None)
    assert (p.start, p.end) == (TODAY, TODAY)


@pytest.mark.parametrize("args, message", [
    ({"period": "week"}, "period must be"),
    ({"period": "7d", "from": "2026-06-01"}, "not both"),
    ({"from": "2026-06-10", "to": "2026-06-01"}, "after"),
    ({"from": "1.6.2026"}, "YYYY-MM-DD"),
    ({"to": "2026-02-30"}, "YYYY-MM-DD"),
])
def test_bad_periods(args, message):
    with pytest.raises(ParamError, match=message):
        resolve_period(args, TODAY, EARLIEST)


@pytest.mark.parametrize("query", ["period=week", "from=2026-06-10&to=2026-06-01", "count=some",
                                   "bucket=year", "by=artist", "limit=x", "limit=-1"])
def test_bad_parameters_give_400(client, query):
    name = "timeline" if "bucket" in query else "top-tracks"
    res = client.get(f"/api/stats/{name}?{query}")
    assert res.status_code == 400
    assert res.json["error"]


@pytest.mark.parametrize("moment, local", [
    # midnight in summer (UTC+3) and in winter (UTC+2)
    (utc(2026, 6, 14, 20, 59, 59), ("2026-06-14", 23, 7)),
    (utc(2026, 6, 14, 21, 0, 0), ("2026-06-15", 0, 1)),
    (utc(2026, 1, 1, 21, 59, 59), ("2026-01-01", 23, 4)),
    (utc(2026, 1, 1, 22, 0, 0), ("2026-01-02", 0, 5)),
    (utc(2025, 12, 31, 21, 59, 59), ("2025-12-31", 23, 3)),
    (utc(2025, 12, 31, 22, 0, 0), ("2026-01-01", 0, 4)),
    # spring forward on 2026-03-29: 03:00 local becomes 04:00
    (utc(2026, 3, 29, 0, 59, 59), ("2026-03-29", 2, 7)),
    (utc(2026, 3, 29, 1, 0, 0), ("2026-03-29", 4, 7)),
    (utc(2026, 3, 28, 21, 59, 59), ("2026-03-28", 23, 6)),
    (utc(2026, 3, 28, 22, 0, 0), ("2026-03-29", 0, 7)),
    # fall back on 2026-10-25: 04:00 local becomes 03:00, the hour repeats
    (utc(2026, 10, 25, 0, 59, 59), ("2026-10-25", 3, 7)),
    (utc(2026, 10, 25, 1, 0, 0), ("2026-10-25", 3, 7)),
    (utc(2026, 10, 24, 20, 59, 59), ("2026-10-24", 23, 6)),
    (utc(2026, 10, 24, 21, 0, 0), ("2026-10-25", 0, 7)),
    (utc(2026, 10, 25, 21, 59, 59), ("2026-10-25", 23, 7)),
    (utc(2026, 10, 25, 22, 0, 0), ("2026-10-26", 0, 1)),
])
def test_local_parts(moment, local):
    assert db.local_parts(moment) == local


@pytest.mark.parametrize("now, today", [
    (datetime(2026, 6, 14, 20, 59, tzinfo=timezone.utc), date(2026, 6, 14)),
    (datetime(2026, 6, 14, 21, 0, tzinfo=timezone.utc), date(2026, 6, 15)),
    (datetime(2026, 1, 1, 21, 59, tzinfo=timezone.utc), date(2026, 1, 1)),
    (datetime(2026, 1, 1, 22, 0, tzinfo=timezone.utc), date(2026, 1, 2)),
])
def test_today_follows_helsinki_midnight(now, today):
    assert db.local_today(now) == today


def test_plays_on_both_sides_of_midnight_fall_in_their_own_day(client):
    plays = [
        {"id": "play-mid-1", "started_at": utc(2026, 6, 13, 20, 59, 0), "track_id": "1", "ms_played": 60_000},
        {"id": "play-mid-2", "started_at": utc(2026, 6, 13, 21, 1, 0), "track_id": "1", "ms_played": 60_000},
        {"id": "play-mid-3", "started_at": utc(2026, 6, 14, 20, 59, 0), "track_id": "1", "ms_played": 60_000},
        {"id": "play-mid-4", "started_at": utc(2026, 6, 14, 21, 1, 0), "track_id": "1", "ms_played": 60_000},
    ]
    post(client, plays)
    day = client.get("/api/stats/summary?from=2026-06-14&to=2026-06-14").json
    assert day["item"]["listens"] == 2
    timeline = client.get("/api/stats/timeline?from=2026-06-13&to=2026-06-15&bucket=day").json["items"]
    assert [(t["t"], t["listens"]) for t in timeline] == [("2026-06-13", 1), ("2026-06-14", 2), ("2026-06-15", 1)]


def test_plays_in_the_dst_gap_hours(client):
    plays = [
        {"id": "play-dst-1", "started_at": utc(2026, 3, 29, 0, 30), "track_id": "1", "ms_played": 60_000},
        {"id": "play-dst-2", "started_at": utc(2026, 3, 29, 1, 30), "track_id": "1", "ms_played": 60_000},
        {"id": "play-dst-3", "started_at": utc(2026, 10, 25, 0, 30), "track_id": "1", "ms_played": 60_000},
        {"id": "play-dst-4", "started_at": utc(2026, 10, 25, 1, 30), "track_id": "1", "ms_played": 60_000},
    ]
    post(client, plays)
    cells = client.get("/api/stats/heatmap?from=2026-01-01&to=2026-12-31").json["items"]
    sunday = {c["hour"]: c["listens"] for c in cells if c["weekday"] == 7 and c["listens"]}
    # 02:30 and 04:30 in March; 03:30 twice in October
    assert sunday == {2: 1, 3: 2, 4: 1}


def make_query(start, end):
    return Query(None, Period("custom", date.fromisoformat(start), date.fromisoformat(end), None))


@pytest.mark.parametrize("start, end, bucket, expected", [
    ("2026-06-09", "2026-06-11", "day", ["2026-06-09", "2026-06-10", "2026-06-11"]),
    ("2026-06-10", "2026-06-22", "week", ["2026-06-08", "2026-06-15", "2026-06-22"]),
    ("2025-12-29", "2026-01-04", "week", ["2025-12-29"]),
    ("2025-11-15", "2026-02-01", "month", ["2025-11-01", "2025-12-01", "2026-01-01", "2026-02-01"]),
    ("2024-02-28", "2024-03-01", "day", ["2024-02-28", "2024-02-29", "2024-03-01"]),
])
def test_buckets(start, end, bucket, expected):
    assert make_query(start, end).buckets(bucket) == expected


def test_fill_keeps_found_rows_and_adds_zeros():
    q = make_query("2026-06-09", "2026-06-11")
    filled = q.fill([{"t": "2026-06-10", "listens": 3}], "day", {"listens": 0, "minutes": 0.0})
    assert filled == [
        {"t": "2026-06-09", "listens": 0, "minutes": 0.0},
        {"t": "2026-06-10", "listens": 3, "minutes": 0.0},
        {"t": "2026-06-11", "listens": 0, "minutes": 0.0},
    ]


@pytest.mark.parametrize("query, length", [
    ("period=30d&bucket=day", 30), ("period=7d&bucket=day", 7), ("period=30d&bucket=week", 6),
    ("period=year&bucket=month", 6), ("period=365d&bucket=month", 13), ("from=2026-06-01&to=2026-06-01", 1),
])
def test_empty_database_gives_zero_filled_series(client, query, length):
    items = client.get(f"/api/stats/timeline?{query}").json["items"]
    assert len(items) == length
    assert all(i["listens"] == 0 and i["plays"] == 0 and i["minutes"] == 0 for i in items)
    days = [i["t"] for i in items]
    assert days == sorted(days) and len(set(days)) == len(days)


def test_empty_database_gives_168_heatmap_cells(client):
    cells = client.get("/api/stats/heatmap").json["items"]
    assert len(cells) == 168
    assert (cells[0]["weekday"], cells[0]["hour"]) == (1, 0)
    assert (cells[-1]["weekday"], cells[-1]["hour"]) == (7, 23)
    assert all(c["listens"] == 0 for c in cells)
