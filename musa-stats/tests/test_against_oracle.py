"""Every stat against tests/oracle.py, a plain Python calculation that shares
no code with the server, over random plays that sit on the edges: midnight,
clock changes, New Year, leap days, the listen limits and session gaps.

ORACLE_WORLDS=200 runs more worlds than the default 12 (300 plays each)."""
import math
import os
import random
from datetime import date, datetime, timedelta, timezone
from fractions import Fraction as F
from itertools import islice

import pytest

import server
from tests import oracle
from tests.conftest import AUTH, TOKEN

WORLDS = int(os.environ.get("ORACLE_WORLDS", 12))
# Decimals each field is rounded to by the server. Everything else is exact.
DIGITS = {"minutes": 1, "minutes_per_day": 1, "average_minutes": 1, "longest_minutes": 1, "weighted_listens": 1,
          "change_pct": 1, "share_change": 1, "skip_rate": 3, "share": 3, "previous_share": 3, "new_share": 3,
          "coverage": 3, "tag_listens": 1, "diversity": 3, "similarity": 3, "top_share": 3, "minor_share": 3,
          "popularity": 3, "average": 3, "average_bpm": 0, "top_artist_share": 3, "top5_artist_share": 3,
          "repeat_rate": 2}
EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
UTC = timezone.utc

# Moments where a date, hour, week, month or year ends in Helsinki, as UTC.
EDGES = [datetime(2024, 2, 28, 22, tzinfo=UTC), datetime(2024, 2, 29, 22, tzinfo=UTC),  # leap day
         datetime(2024, 12, 31, 22, tzinfo=UTC), datetime(2025, 12, 31, 22, tzinfo=UTC),
         datetime(2025, 3, 30, 1, tzinfo=UTC), datetime(2025, 10, 26, 1, tzinfo=UTC),   # clock changes
         datetime(2025, 3, 29, 22, tzinfo=UTC), datetime(2025, 3, 30, 21, tzinfo=UTC),
         datetime(2025, 10, 25, 21, tzinfo=UTC), datetime(2025, 10, 26, 22, tzinfo=UTC),
         datetime(2025, 10, 26, 0, 30, tzinfo=UTC), datetime(2025, 12, 28, 22, tzinfo=UTC),
         datetime(2025, 11, 30, 22, tzinfo=UTC), datetime(2025, 6, 30, 21, tzinfo=UTC)]
TODAYS = [date(2024, 2, 29), date(2024, 3, 1), date(2025, 1, 1), date(2025, 3, 30), date(2025, 3, 31),
          date(2025, 10, 26), date(2025, 10, 27), date(2025, 12, 31), date(2026, 1, 1), date(2026, 1, 5)]


def same(got, want, key=None, path=""):
    if isinstance(want, dict):
        for k, v in want.items():
            assert k in got, f"{path}.{k} missing"
            same(got[k], v, k, f"{path}.{k}")
    elif isinstance(want, list):
        assert len(got) == len(want), f"{path}: {len(got)} rows, expected {len(want)}: {got} / {want}"
        for i, (g, w) in enumerate(zip(got, want)):
            same(g, w, key, f"{path}[{i}]")
    elif key in DIGITS and want is not None:
        assert got is not None, path
        # Half a unit of the last decimal; minutes_per_day divides rounded minutes.
        slack = 0.5 * 10 ** -DIGITS[key] * (1.6 if key == "minutes_per_day" else 1) + 1e-9
        assert abs(got - float(want)) <= slack, f"{path}: {got}, expected {float(want)}"
    else:
        assert got == want, f"{path}: {got!r}, expected {want!r}"


def make_world(rng):
    genres = ["pop", "rock", "jazz", "soul", "folk", "metal", "ambient", "techno", "hip hop"]
    tracks = {}
    for i in range(rng.randint(1, 14)):
        t = {"artists": rng.sample(["a1", "a2", "a3", "a4", "a5", "a6", "a7"], rng.randint(0, 3)),
             "album": rng.choice([None, "al1", "al2", "al3"]),
             "genres": rng.sample(genres, rng.choice([0, 1, 1, 2, 3, 4, 7])), "moods": rng.sample(["sad", "calm", "happy"], rng.randint(0, 3)),
             "bpm": rng.choice([None, 0, 49.99, 50, 59.99, 60, 120.5, 199.9, 200, 260]),
             "key": rng.choice([None, "", "FSharp", "C", "BFlat"]), "keyScale": rng.choice([None, "MINOR", "MAJOR"]),
             "popularity": rng.choice([None, 0, 0.5, 1, 0.333])}
        tracks[f"t{i}"] = t
    years = {"al1": "1999-12-31", "al2": "2000", "al3": rng.choice([None, "", "2024-02-29"])}
    today = rng.choice(TODAYS)
    plays, clock = [], None
    for i in range(300):
        if clock and rng.random() < 0.4:   # carry on from the last play, around the session gap
            ts = clock + rng.choice([0, 0.5, 60, 1199.5, 1200, 1200.5, 3600])
        else:
            kind = rng.random()
            if kind < 0.45:
                base = rng.choice(EDGES)
            elif kind < 0.75:              # near the ends of the usual periods
                base = datetime(today.year, today.month, today.day, tzinfo=UTC) - timedelta(
                    days=rng.choice([-1, 0, 1, 2, 6, 7, 13, 14, 29, 30, 59, 60, 89, 90]), hours=rng.choice([2, 3, 0]))
            else:
                base = datetime(today.year, today.month, today.day, tzinfo=UTC) - timedelta(days=rng.randint(0, 800))
            ts = (base - EPOCH).total_seconds() + rng.choice([-3600, -1, -0.001, 0, 0.001, 1, 1800, 3599.999, 3600])
        dur = rng.choice([None, 0, -5, 40_000, 59_999, 60_000, 60_001, 200_001, 479_998, 480_000, 480_001, 600_000])
        half = (dur or 0) / 2
        ms = rng.choice([None, 0, 29_999, 30_000, 30_001, 239_999, 240_000, math.floor(half), math.ceil(half),
                         max(0, math.ceil(half) - 1), rng.randint(0, 700_000)])
        p = {"id": f"play-{rng.randrange(290):05d}", "started_at": ts, "ms_played": ms, "duration_ms": dur,
             "track_id": rng.choice(list(tracks)), "end_reason": rng.choice(
                 [None, "finished", "skipped_next", "skipped_prev", "stopped", "error"]),
             "paused_ms": rng.choice([None, 0, 90_000]), "start_position_ms": rng.choice([None, 0, 30_000, 10**7]),
             "quality": rng.choice([None, "LOW", "HIGH", "unknown"]), "device": rng.choice([None, "iPhone 13", "Ä'\"; --"]),
             "context": rng.choice([None, {}, {"type": None}, {"type": "album"}, {"type": "radio", "id": "1"}])}
        stop = ts + ((ms or 0) + (p["paused_ms"] or 0)) / 1000
        p["ended_at"] = rng.choice([None, stop, stop + 30])
        clock = stop
        plays.append(p)
    return tracks, years, today, plays


def period_for(rng, today, first):
    name = rng.choice(["7d", "30d", "90d", "365d", "year", "all", "custom", "custom"])
    if name == "custom":
        a = today - timedelta(days=rng.choice([0, 1, 30, 31, 32, 399, 400, 401, 700]))
        z = min(today + timedelta(days=rng.choice([0, 3])), a + timedelta(days=rng.choice([0, 1, 30, 31, 399, 400, 900])))
        q = f"from={a}&to={z}"
    else:
        z = today
        a = {"year": date(today.year, 1, 1), "all": min(first, today)}.get(name) or today - timedelta(days=int(name[:-1]) - 1)
        q = f"period={name}"
    n = (z - a).days + 1
    return q, a, z, None if name == "all" else (a - timedelta(days=n), a - timedelta(days=1))


def store(client, tracks, years, plays, rng):
    snapshots = [{"id": k, "title": f"Track {k}", "genres": [g.upper() for g in t["genres"]], "toneTags": t["moods"],
                  "artists": [{"id": a, "name": a.upper()} for a in t["artists"]],
                  **{f: t[f] for f in ("bpm", "key", "keyScale", "popularity") if t[f] is not None},
                  **({"album": {"id": t["album"], "title": t["album"], "releaseDate": years[t["album"]]}} if t["album"] else {})}
                 for k, t in tracks.items()]
    assert client.post("/api/tracks", json={"tracks": snapshots}, headers=AUTH).status_code == 200
    i = 0
    while i < len(plays):                  # batches of random size, in order, with repeats of ids
        n = rng.randint(1, 80)
        res = client.post("/api/plays", json={"plays": plays[i:i + n]}, headers=AUTH)
        assert res.status_code == 200, res.json
        i += n
    return list({p["id"]: p for p in plays}.values())  # the last version of each play counts


def check_order(items, rank):
    keys = [rank(x) for x in items]
    assert keys == sorted(keys), keys


@pytest.mark.parametrize("seed", range(WORLDS))
def test_every_stat_agrees_with_plain_python(tmp_path, seed):
    rng = random.Random(seed)
    tracks, years, today, plays = make_world(rng)
    client = server.create_app(db_path=tmp_path / "w.db", token=TOKEN, today=lambda: today).test_client()
    kept = store(client, tracks, years, plays, rng)
    first = min(oracle.helsinki(p["started_at"])[0] for p in kept)

    for _ in range(6):
        q, a, z, prev = period_for(rng, today, first)
        count = rng.choice(["listens", "all"])
        o = oracle.Oracle(kept, tracks, today, count, a, z, prev)
        q = f"{q}&count={count}"

        def get(name, extra=""):
            res = client.get(f"/api/stats/{name}?{q}{extra}")
            assert res.status_code == 200, (name, q, res.json)
            assert (res.json["period"]["from"], res.json["period"]["to"]) == (a.isoformat(), z.isoformat())
            return res.json
        where = f"seed {seed} {q} "

        same(get("summary")["item"], o.summary(), path=where + "summary")
        b = rng.choice(["auto", "day", "week", "month"])
        bucket = oracle.auto(a, z) if b == "auto" else b
        same(get("timeline", f"&bucket={b}")["items"], o.timeline(bucket), path=where + "timeline")
        heat = o.heatmap()
        same(get("heatmap")["items"], heat, path=where + "heatmap")
        n = sum(c["listens"] for c in heat)
        for name, key, values in (("hours", "hour", range(24)), ("weekdays", "weekday", range(1, 8))):
            want = []
            for v in values:
                cells = [c for c in heat if c[key] == v]
                k = sum(c["listens"] for c in cells)
                want.append({key: v, "listens": k, "minutes": sum(c["minutes"] for c in cells), "share": F(k, n) if n else F(0)})
            same(get(name)["items"], want, path=where + name)
        want = o.streaks()
        if any(p["date"] > today for p in o.counted_all):   # see the streak test in test_edge_cases.py
            want = {k: v for k, v in want.items() if not k.startswith("current")}
        same(get("streaks")["item"], want, path=where + "streaks")
        same(get("discovery", f"&bucket={b}")["items"], o.discovery(bucket), path=where + "discovery")
        for by in ("quality", "context_type", "device", "end_reason"):
            same(get("breakdown", f"&by={by}")["items"], o.breakdown(by), path=where + by)

        for group in ("tracks", "artists", "albums"):
            want, by, limit = o.top(group), rng.choice(["listens", "minutes"]), rng.choice([0, 1, 3, 500])
            items = get(f"top-{group}", f"&by={by}&limit={limit}")["items"]
            assert len(items) == min(limit, len(want))
            for x in items:
                same(x, want[x["id"]], path=where + f"top-{group} {x['id']}")
            check_order(items, lambda x: (-x[by], -x["listens"], x["id"]))
            if by == "listens":            # nothing better was left out
                assert [x["id"] for x in items] == sorted(want, key=lambda i: (-want[i]["listens"], i))[:limit]
            for rising in (True, False):
                got = get("trends", f"&group={group}&direction={'rising' if rising else 'falling'}&limit={limit}")["items"]
                same(got, o.trends(group, rising, limit), path=where + f"trends {group}")
            floor = rng.choice([0, 1, 3, 9])
            want = o.skips(group, max(floor, 1))
            items = get("skips", f"&group={group}&min_plays={floor}&limit={limit}")["items"]
            assert len(items) == min(limit, len(want))
            for x in items:
                same(x, want[x["id"]], path=where + f"skips {group}")
            check_order(items, lambda x: (-x["skip_rate"], -x["skips"], x["id"]))
        same(get("skip-positions")["items"], o.skip_positions(), path=where + "skip-positions")

        body = get("genre-timeline", f"&bucket={b}&top=3")
        mix = o.genre_mix(bucket)
        overall = sum(mix.values(), start=type(next(iter(mix.values())))())
        names = sorted(overall, key=lambda g: (-overall[g], g))[:3]
        if len({overall[g] for g in overall}) == len(overall):   # exact ties fall either way in floats
            assert body["genres"] == names + (["other"] if len(overall) > 3 else [])
        assert [r["t"] for r in body["items"]] == [t.isoformat() for t in mix]
        for r in body["items"]:
            m = mix[date.fromisoformat(r["t"])]
            total, listed = sum(m.values()), body["genres"]
            same(r["weighted_listens"], total, "weighted_listens", where)
            for part in r["genres"]:
                w = m[part["genre"]] if part["genre"] != "other" else sum(v for g, v in m.items() if g not in listed)
                same(part, {"weighted_listens": F(w), "share": F(w, total) if total else F(0)}, path=where + "genre-timeline")

        want = o.genre_trends()
        for sign, direction in ((1, "rising"), (-1, "falling")):
            items = get("genre-trends", f"&direction={direction}&limit=500")["items"]
            for x in items:
                same(x, want[x["genre"]], path=where + "genre-trends")
                assert x["share_change"] * sign > 0
            missing = set(want) - {x["genre"] for x in items}
            assert all(want[g]["share_change"] * sign <= 0.0501 for g in missing)
            check_order(items, lambda x: (-abs(x["share_change"]), x["genre"]))

        body, seen = get("taste-shifts", f"&bucket={b}"), None
        kinds = len(overall)
        for r in body["items"]:
            m = mix[date.fromisoformat(r["t"])]
            total = sum(m.values())
            assert r["genre_count"] == len(m)
            if not m:
                assert (r["top_genre"], r["top_share"], r["diversity"], r["similarity"]) == (None,) * 4
                continue
            same(r["top_share"], max(m.values()) / total, "top_share", where + "taste-shifts")
            h = -sum(float(w / total) * math.log(w / total) for w in m.values())
            same(r["diversity"], h / math.log(kinds) if kinds > 1 else 0.0, "diversity", where + "taste-shifts")
            if seen is None:
                assert r["similarity"] is None
            else:
                dot = sum(m[g] * seen[g] for g in m)
                norm = math.sqrt(sum(v * v for v in m.values())) * math.sqrt(sum(v * v for v in seen.values()))
                same(r["similarity"], float(dot) / norm, "similarity", where + "taste-shifts")
            seen = m

        rows, info = o.sessions(bucket)
        body = get("sessions", f"&bucket={b}")
        same(body["items"], rows, path=where + "sessions")
        same(body, info, path=where + "sessions")
        same(get("familiarity", f"&bucket={b}")["items"], o.familiarity(bucket), path=where + "familiarity")
        limit = rng.choice([0, 2, 500])
        same(get("on-repeat", f"&limit={limit}")["items"], o.on_repeat(limit), path=where + "on-repeat")

        counted = o.within(o.counted_all)
        meta = [tracks[p["track_id"]] for p in counted]
        for name, field in (("top-genres", "genres"), ("top-moods", "moods")):
            same(get(name, "&limit=500")["coverage"], o.coverage(field), "coverage", where + name)

        body = get("tempo")
        bpm = [t["bpm"] for t in meta if t["bpm"]]
        bins = [max(50, min(190, int(v // 10) * 10)) for v in bpm]
        same(body["items"], [{"from_bpm": v, "to_bpm": v + 10, "listens": bins.count(v),
                              "share": F(bins.count(v), len(bins)) if bins else F(0)} for v in range(50, 200, 10)], path=where)
        same(body["average_bpm"], sum(bpm) / len(bpm) if bpm else None, "average_bpm", where + "tempo")

        body = get("keys")
        known = [(t["key"], t["keyScale"]) for t in meta if t["key"]]
        assert sum(x["listens"] for x in body["items"]) == len(known)
        label = {"FSharp": "F♯", "C": "C", "BFlat": "B♭"}
        for x in body["items"]:
            match = [k for k in known if x["value"] == label[k[0]] + (f" {k[1].lower()}" if k[1] else "")]
            assert x["listens"] == len(match)
        same(body["minor_share"], F(sum(k[1] == "MINOR" for k in known), len(known)) if known else None, "minor_share", where)

        body = get("popularity", f"&bucket={b}")
        pop = [(oracle.bstart(p["date"], bucket).isoformat(), t["popularity"]) for p, t in zip(counted, meta)
               if t["popularity"] is not None]
        same(body["average"], sum(v for _, v in pop) / len(pop) if pop else None, "average", where + "popularity")
        for r in body["items"]:
            v = [v for t, v in pop if t == r["t"]]
            assert r["listens"] == len(v)
            same(r["popularity"], sum(v) / len(v) if v else None, "popularity", where + "popularity")

        for by in ("year", "decade"):
            body = get("release-years", f"&by={by}")
            ys = sorted(int(years[t["album"]][:4]) for t in meta if t["album"] and years[t["album"]])
            vals = [f"{y // 10 * 10}s" if by == "decade" else str(y) for y in ys]
            assert [(x["value"], x["listens"]) for x in body["items"]] == [(v, vals.count(v)) for v in dict.fromkeys(vals)]
            assert body["median_year"] == (ys[len(ys) // 2] if ys else None)

        spread = sorted((len(c) for c in o.grouped("artists", counted).values()), reverse=True)
        s = sum(spread)
        total = sum(overall.values())
        item = get("variety")["item"]
        same(item, {"listens": len(counted), "tracks": len({p["track_id"] for p in counted}), "artists": len(spread),
                    "genre_count": kinds, "top_artist_share": F(spread[0], s) if s else None,
                    "top5_artist_share": F(sum(spread[:5]), s) if s else None,
                    "repeat_rate": F(len(counted), len({p["track_id"] for p in counted})) if counted else None}, path=where + "variety")
        if kinds:
            h = -sum(float(w / total) * math.log(w / total) for w in overall.values())
            same(item["diversity"], h / math.log(kinds) if kinds > 1 else 0.0, "diversity", where + "variety")

        for kind, group in (("track", "tracks"), ("artist", "artists"), ("album", "albums")):
            for x in islice(o.grouped(group, o.every), 2):
                member = lambda p: x in o.ids(p, group)
                every = [p for p in o.within(o.every) if member(p)]
                mine = [p for p in counted if member(p)]
                item = get(f"{kind}/{x}")["item"]
                skips = sum(p["skip"] for p in every)
                same(item, {"listens": len(mine), "minutes": oracle.minutes(mine), "plays": len(every), "skips": skips,
                            "skip_rate": F(skips, len(every)) if every else None,
                            "first_played": min((p["date"].isoformat() for p in mine), default=None),
                            "last_played": max((p["date"].isoformat() for p in mine), default=None),
                            "active_days": len({p["date"] for p in mine})}, path=where + kind)
                line = [{k: v for k, v in r.items() if k != "plays"} for r in o.timeline(oracle.auto(a, z), member)]
                same(item["timeline"], line, path=where + kind + " timeline")
                if kind != "track":
                    per = {}
                    for p in mine:
                        per.setdefault(p["track_id"], []).append(p)
                    assert len(item["top_tracks"]) == min(10, len(per))
                    for t in item["top_tracks"]:
                        same(t, {"listens": len(per[t["id"]]), "minutes": oracle.minutes(per[t["id"]])}, path=where)
                    check_order(item["top_tracks"], lambda t: (-t["listens"], -t["minutes"], t["id"]))
                days = sorted({p["date"] for p in mine})
                same(get(f"{kind}/{x}/dates")["items"],
                     [{"date": d.isoformat(), "listens": len(c), "minutes": oracle.minutes(c)}
                      for d in days for c in [[p for p in mine if p["date"] == d]]], path=where + kind + " dates")


@pytest.mark.parametrize("seed", range(WORLDS))
def test_top_genres_and_moods_agree_with_plain_python(tmp_path, seed):
    """`share` is computed from the already rounded weighted_listens."""
    rng = random.Random(seed)
    tracks, years, today, plays = make_world(rng)
    client = server.create_app(db_path=tmp_path / "w.db", token=TOKEN, today=lambda: today).test_client()
    kept = store(client, tracks, years, plays, rng)
    for days in (7, 90):
        a = today - timedelta(days=days - 1)
        o = oracle.Oracle(kept, tracks, today, "listens", a, today, None)
        for name, field, key in (("top-genres", "genres", "genre"), ("top-moods", "moods", "mood")):
            body = client.get(f"/api/stats/{name}?period={days}d&limit=500").json
            want = o.top_tags(field)
            assert {x[key] for x in body["items"]} == set(want)
            for x in body["items"]:
                w = want[x[key]]
                series = w.pop("series")
                same(x, w, path=f"seed {seed} {name} {x[key]}")
                assert [s["t"] for s in x["series"]] == [s["t"] for s in series]
                for got, exact in zip(x["series"], series):
                    same(got["listens"], exact["listens"], "tag_listens", name)


def test_the_oracles_clock_agrees_with_zoneinfo():
    from zoneinfo import ZoneInfo
    tz, rng = ZoneInfo("Europe/Helsinki"), random.Random(1)
    moments = [(e - EPOCH).total_seconds() + s for e in EDGES for s in (-3601, -1, 0, 1, 3599, 3600, 3601)]
    moments += [rng.uniform(946_684_800, 2_000_000_000) for _ in range(5000)]
    for ts in moments:
        t = datetime.fromtimestamp(ts, tz)
        assert oracle.helsinki(ts) == (t.date(), t.hour, t.isoweekday()), ts
