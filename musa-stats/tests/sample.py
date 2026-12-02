"""A small fixed listening history for the endpoint tests.

Today is Monday 2026-06-15 in Helsinki. Each play is (id, local start time,
track, ms_played, end_reason). The comments say how the counting rules
classify each play, so the expected values in test_endpoints.py can be
checked by hand.
"""
from datetime import date, datetime

from db import TZ

TODAY = date(2026, 6, 15)

ARTISTS = {
    "a1": {"id": "a1", "name": "Aurora Lane", "image": "https://img.example/a1.jpg"},
    "a2": {"id": "a2", "name": "Brass Owls"},
    "a3": {"id": "a3", "name": "Cello Moth"},
}
ALBUMS = {
    "al1": {"id": "al1", "title": "First Light", "releaseDate": "2020-03-01",
            "image": "https://img.example/al1.jpg", "artists": [ARTISTS["a1"]]},
    "al2": {"id": "al2", "title": "Night Shift", "releaseDate": "2022-10-10"},
}
TRACKS = {
    "t1": {"id": "t1", "title": "Dawn", "duration": "PT3M20S", "album": ALBUMS["al1"], "artists": [ARTISTS["a1"]]},
    "t2": {"id": "t2", "title": "Noon", "duration": "PT5M", "album": ALBUMS["al1"], "artists": [ARTISTS["a1"]]},
    "t3": {"id": "t3", "title": "Dusk", "duration": "PT3M", "album": ALBUMS["al2"], "artists": [ARTISTS["a2"]]},
    "t4": {"id": "t4", "title": "Duet", "version": "Live", "duration": "PT4M", "album": ALBUMS["al1"],
           "artists": [ARTISTS["a1"], ARTISTS["a3"]]},
    "t5": {"id": "t5", "title": "Owl Song", "duration": "PT10M", "album": ALBUMS["al2"],
           "artists": [ARTISTS["a2"]], "bpm": 92, "keyScale": "MINOR"},
}

PLAYS = [
    # this week, 2026-06-09 to 2026-06-15
    ("p01", "2026-06-15 08:00", "t1", 200_000, "finished"),      # listen
    ("p02", "2026-06-15 08:04", "t2", 100_000, "skipped_next"),  # skip: under half and under 4 min
    ("p03", "2026-06-15 08:06", "t3", 90_000, "finished"),       # listen: exactly half of 3 min
    ("p04", "2026-06-14 22:30", "t4", 240_000, "finished"),      # listen
    ("p05", "2026-06-14 23:59", "t5", 240_000, "stopped"),       # listen: 4 min of a 10 min track
    ("p06", "2026-06-13 12:00", "t1", 29_999, "skipped_next"),   # skip: under 30 s
    ("p07", "2026-06-13 12:01", "t1", 30_000, "skipped_next"),   # skip: 30 s but under half
    ("p08", "2026-06-13 12:02", "t3", 180_000, "finished"),      # listen
    ("p09", "2026-06-10 18:00", "t1", 200_000, "finished"),      # listen
    ("p10", "2026-06-10 18:04", "t4", 120_000, "skipped_prev"),  # listen: half, so not a skip
    ("p11", "2026-06-12 15:00", "t6", 200_000, "finished"),      # listen, track without metadata
    # the week before, 2026-06-02 to 2026-06-08
    ("p12", "2026-06-05 10:00", "t1", 200_000, "finished"),      # listen
    ("p13", "2026-06-05 10:04", "t2", 150_000, "finished"),      # listen: exactly half
    ("p14", "2026-06-05 10:07", "t3", 50_000, "skipped_next"),   # skip
    # earlier
    ("p15", "2026-05-20 09:00", "t2", 300_000, "finished"),      # listen
    ("p16", "2026-05-20 09:05", "t5", 239_999, "skipped_next"),  # skip: just under 4 min
    ("p17", "2026-03-29 02:30", "t1", 200_000, "finished"),      # listen, night of the DST change
    ("p18", "2026-01-01 00:10", "t3", 180_000, "finished"),      # listen, first minutes of the year
    ("p19", "2025-12-31 23:50", "t3", 180_000, "finished"),      # listen, last minutes of 2025
]


def timestamp(local):
    return datetime.strptime(local, "%Y-%m-%d %H:%M").replace(tzinfo=TZ).timestamp()


def plays():
    out = []
    for play_id, local, track, ms, reason in PLAYS:
        play = {
            "id": f"sample-{play_id}",
            "started_at": timestamp(local),
            "ms_played": ms,
            "end_reason": reason,
            "source": "ios",
            "quality": "LOSSLESS" if play_id < "p10" else "HIGH",
            "context": {"type": "album" if track in ("t1", "t2") else "playlist"},
        }
        if track in TRACKS:
            play["track"] = TRACKS[track]
        else:
            play["track_id"] = "6000"
            play["duration_ms"] = 200_000
        out.append(play)
    return out
