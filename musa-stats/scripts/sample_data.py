"""Fill a development database with a year of made-up plays.

    uv run python scripts/sample_data.py --db sample.db
    MUSA_DB=sample.db uv run python server.py

The plays follow daily and weekly habits, favourite artists change every few
weeks, new artists turn up over the year, and about one play in six is a
skip. Every generated play id starts with "sample-". The script refuses to
write to a database that holds any other plays, so it can't mix fake plays
into the real log.
"""
import argparse
import random
import sqlite3
import sys
from datetime import date, datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import db  # noqa: E402

WORDS_A = ["Aurora", "Brass", "Cedar", "Dusk", "Echo", "Fern", "Glass", "Harbor", "Ivory", "Juniper",
           "Kite", "Lumen", "Marrow", "Neon", "Opal", "Paper", "Quiet", "Rust", "Salt", "Tidal",
           "Umber", "Velvet", "Willow", "Yarrow", "Zephyr", "Amber", "Birch", "Cobalt", "Delta",
           "Ember"]
WORDS_B = ["Owls", "Lanes", "Machines", "Rivers", "Choir", "Hearts", "Satellites", "Wolves",
           "Lights", "Gardens", "Static", "Parade", "Collective", "Signals", "Tides", "Club"]
FIRST = ["Aino", "Eero", "Lea", "Otto", "Mira", "Juho", "Nea", "Vilja", "Sami", "Iida", "Kai",
         "Ella", "Tuuli", "Onni", "Sara"]
LAST = ["Virta", "Halme", "Koski", "Lumi", "Rinne", "Salo", "Aalto", "Niemi", "Kivi", "Laine"]
TITLE_WORDS = ["Night", "Summer", "Blue", "Gold", "Static", "Northern", "Paper", "Slow", "Electric",
               "Quiet", "Silver", "Late", "Open", "Distant", "Wild", "Soft", "Hollow", "Bright",
               "Winter", "Lost", "Heavy", "Little", "Endless", "Broken", "Second"]
TITLE_NOUNS = ["Light", "Water", "Roads", "Heart", "Lines", "Signals", "Garden", "Window", "Sky",
               "Fire", "Machine", "Harbor", "Dream", "Season", "Mirror", "Echo", "Forest", "City",
               "Morning", "Shore", "Letters", "Hands", "Waves", "Stars"]
ROUTES = [("AirPods Pro", "wifi", 40), ("iPhone speaker", "wifi", 12), ("CarPlay", "cellular", 10),
          ("WH-1000XM4", "wifi", 14), ("AirPods Pro", "cellular", 14), ("HomePod", "wifi", 10)]
CONTEXTS = [("album", 35), ("playlist", 30), ("artist", 12), ("search", 8), ("queue", 8),
            ("radio", 7)]


def weighted(rng, pairs):
    return rng.choices([p[:-1] if len(p) > 2 else p[0] for p in pairs], [p[-1] for p in pairs])[0]


def make_library(rng, n_artists=70):
    used, artists = set(), []
    while len(artists) < n_artists:
        if rng.random() < 0.55:
            name = f"{rng.choice(WORDS_A)} {rng.choice(WORDS_B)}"
        else:
            name = f"{rng.choice(FIRST)} {rng.choice(LAST)}"
        if name in used:
            continue
        used.add(name)
        artists.append({"id": str(1000 + len(artists)), "name": name, "popularity": round(rng.random(), 2)})
    albums, tracks = [], []
    for artist in artists:
        for _ in range(rng.choice([1, 1, 2, 2, 3, 4])):
            album_id = str(50_000 + len(albums))
            title = f"{rng.choice(TITLE_WORDS)} {rng.choice(TITLE_NOUNS)}"
            released = date(rng.randint(1995, 2026), rng.randint(1, 12), rng.randint(1, 28))
            n = rng.randint(6, 14)
            album = {"id": album_id, "title": title, "releaseDate": released.isoformat(),
                     "barcodeId": str(rng.randint(10**11, 10**12 - 1)), "numberOfItems": n,
                     "type": "ALBUM" if n > 7 else "EP", "artist": artist}
            albums.append(album)
            for i in range(n):
                seconds = max(95, min(600, int(rng.lognormvariate(5.4, 0.25))))
                credits = [artist]
                if rng.random() < 0.12:
                    credits.append(rng.choice(artists))
                tracks.append({
                    "id": str(100_000 + len(tracks)),
                    "title": f"{rng.choice(TITLE_WORDS)} {rng.choice(TITLE_NOUNS)}",
                    "version": "Remastered" if rng.random() < 0.05 else None,
                    "isrc": f"FI{rng.choice('ABCDEFG')}{rng.randint(10, 99)}{rng.randint(10**6, 10**7 - 1)}",
                    "duration": f"PT{seconds // 60}M{seconds % 60}S",
                    "seconds": seconds,
                    "explicit": rng.random() < 0.08,
                    "bpm": rng.randint(70, 170),
                    "key": rng.choice(["A", "B", "C", "D", "E", "F", "G", "CSharp", "FSharp"]),
                    "keyScale": rng.choice(["MAJOR", "MINOR"]),
                    "popularity": round(rng.random(), 2),
                    "trackNumber": i + 1,
                    "volumeNumber": 1,
                    "album": album,
                    "credits": list({a["id"]: a for a in credits}.values()),
                    "appeal": rng.betavariate(5, 2),  # how rarely the track gets skipped
                })
    by_artist = {}
    for t in tracks:
        by_artist.setdefault(t["album"]["artist"]["id"], []).append(t)
    return artists, albums, tracks, by_artist


def snapshot(track):
    album = track["album"]
    return {
        "id": track["id"], "title": track["title"], "version": track["version"],
        "isrc": track["isrc"], "duration": track["duration"], "explicit": track["explicit"],
        "bpm": track["bpm"], "key": track["key"], "keyScale": track["keyScale"],
        "popularity": track["popularity"], "trackNumber": track["trackNumber"],
        "volumeNumber": track["volumeNumber"],
        "album": {k: album[k] for k in ("id", "title", "releaseDate", "barcodeId", "numberOfItems", "type")}
        | {"artists": [{"id": album["artist"]["id"], "name": album["artist"]["name"]}]},
        "artists": [{"id": a["id"], "name": a["name"], "popularity": a["popularity"]}
                    for a in track["credits"]],
    }


def generate(rng, days, end):
    artists, albums, tracks, by_artist = make_library(rng)
    start = end - timedelta(days=days - 1)
    # Each artist turns up on some day of the year; a third are known from the start.
    found_on = {a["id"]: (start if rng.random() < 0.35 else start + timedelta(days=rng.randrange(days)))
                for a in artists}
    base = {a["id"]: 1 / (i + 1) ** 0.8 for i, a in enumerate(rng.sample(artists, len(artists)))}
    plays, n = [], 0
    phase_artists, phase_end = [], start
    for offset in range(days):
        day = start + timedelta(days=offset)
        if day >= phase_end:  # a new set of favourites every 3 to 8 weeks
            phase_end = day + timedelta(days=rng.randint(21, 56))
            phase_artists = rng.sample(artists, 4)
        weekend = day.weekday() >= 5
        if rng.random() < (0.06 if weekend else 0.1):
            continue
        known = [a for a in artists if found_on[a["id"]] <= day]
        weights = [base[a["id"]] * (6 if a in phase_artists else 1)
                   * (4 if (day - found_on[a["id"]]).days < 14 else 1) for a in known]
        for _ in range(rng.choice([2, 3, 3, 4] if weekend else [1, 2, 2, 3])):
            hour = rng.choices(range(24), [1, 0.5, 0.2, 0.1, 0.1, 0.2, 1, 4, 5, 2, 2, 2, 4, 2, 2, 2, 3,
                                           5, 4, 5, 6, 6, 4, 2])[0]
            moment = datetime(day.year, day.month, day.day, hour, rng.randrange(60),
                              rng.randrange(60), tzinfo=db.TZ).timestamp()
            route, network = weighted(rng, ROUTES)
            context_type = weighted(rng, CONTEXTS)
            artist = rng.choices(known, weights)[0]
            if context_type == "album":
                album = rng.choice([al for al in albums if al["artist"] is artist])
                queue = [t for t in by_artist[artist["id"]] if t["album"] is album]
                context = {"type": "album", "id": album["id"], "name": album["title"]}
            else:
                pool = rng.choices(known, weights, k=8)
                queue = [rng.choice(by_artist[a["id"]]) for a in pool for _ in range(2)]
                rng.shuffle(queue)
                context = {"type": context_type, "id": str(rng.randint(1, 40)),
                           "name": f"{rng.choice(TITLE_WORDS)} mix" if context_type == "playlist" else None}
            linux = rng.random() < 0.08
            queue = queue[: rng.randint(3, 16)]
            for i, track in enumerate(queue):
                duration_ms = track["seconds"] * 1000
                last = i == len(queue) - 1
                r = rng.random()
                if r > track["appeal"] * 1.05:
                    reason = "skipped_prev" if rng.random() < 0.08 else "skipped_next"
                    ms = int(min(duration_ms * 0.9, rng.expovariate(1 / 35_000) + 2000))
                elif last and rng.random() < 0.3:
                    reason, ms = "stopped", int(duration_ms * rng.uniform(0.2, 0.95))
                else:
                    reason, ms = "finished", duration_ms
                pause = int(rng.expovariate(1 / 20_000)) if rng.random() < 0.1 else 0
                n += 1
                plays.append({
                    "id": f"sample-{n:06d}",
                    "started_at": round(moment, 3),
                    "ended_at": round(moment + (ms + pause) / 1000, 3),
                    "ms_played": ms,
                    "duration_ms": duration_ms,
                    "end_reason": reason,
                    "source": "linux-cli" if linux else "ios",
                    "device": "desktop" if linux else "iPhone 13",
                    "quality": rng.choice(["LOSSLESS", "LOSSLESS", "HI_RES_LOSSLESS"])
                    if network == "wifi" or linux else "HIGH",
                    "start_position_ms": 0,
                    "paused_ms": pause,
                    "shuffle": context_type in ("playlist", "artist") and rng.random() < 0.6,
                    "repeat_mode": "off" if rng.random() < 0.9 else "all",
                    "output_route": "desktop speakers" if linux else route,
                    "network": "wifi" if linux else network,
                    "reported_to_tidal": rng.random() < 0.8,
                    "context": context,
                    "track": snapshot(track),
                })
                moment += (ms + pause) / 1000 + rng.uniform(0.2, 2)
    return plays


GENRES = ["pop", "rock", "indie", "electronic", "hip hop", "jazz", "soul", "folk", "metal", "classical",
          "r&b", "ambient"]
MOODS = ["Happy", "Sad", "Calm", "Energetic", "Dark", "Romantic", "Dreamy"]


def details(rng, plays):
    """Track details as Musa sends them to POST /api/tracks: each artist has one
    or two genres, and its tracks have those and a mood or two. Uses its own
    random generator, so the plays stay the same for a given seed."""
    genres, out = {}, {}
    for play in plays:
        track = play["track"]
        if track["id"] in out:
            continue
        artist = track["album"]["artists"][0]["id"]
        if artist not in genres:
            genres[artist] = rng.sample(GENRES, rng.choice([1, 1, 2]))
        out[track["id"]] = {"id": track["id"], "genres": genres[artist],
                            "toneTags": rng.sample(MOODS, rng.choice([0, 1, 2]))}
    return list(out.values())


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--db", required=True, help="database file to fill, such as sample.db")
    parser.add_argument("--days", type=int, default=365)
    parser.add_argument("--end", type=date.fromisoformat, default=datetime.now(db.TZ).date(),
                        help="last day with plays, YYYY-MM-DD, default today")
    parser.add_argument("--seed", type=int, default=7)
    args = parser.parse_args()

    if args.days < 1:
        sys.exit("--days must be at least 1.")
    path = Path(args.db)
    # The server's own database, even right after a reset, when it's empty.
    if path.resolve() == (Path(__file__).resolve().parent.parent / "musa-stats.db").resolve():
        sys.exit(f"{path} is the server's own database. Refusing to add sample plays to it.")
    if path.exists():
        conn = sqlite3.connect(path)
        try:
            real = conn.execute("SELECT COUNT(*) FROM plays WHERE id NOT LIKE 'sample-%'").fetchone()[0]
        except sqlite3.OperationalError:
            real = 0
        conn.close()
        if real:
            sys.exit(f"{path} holds {real} real plays. Refusing to add sample plays to it.")
    db.init_db(path)
    plays = generate(random.Random(args.seed), args.days, args.end)
    conn = db.connect(path)
    for i in range(0, len(plays), db.MAX_BATCH):
        db.ingest(conn, plays[i:i + db.MAX_BATCH])
    tracks = details(random.Random(args.seed + 1), plays)
    for i in range(0, len(tracks), db.MAX_BATCH):
        db.store_details(conn, tracks[i:i + db.MAX_BATCH])
    conn.close()
    print(f"Wrote {len(plays)} sample plays from {plays[0]['id']} to {plays[-1]['id']} into {path}")


if __name__ == "__main__":
    main()
