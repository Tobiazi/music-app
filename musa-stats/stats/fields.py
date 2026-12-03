"""Every field a stats endpoint returns, with its type and unit.

An endpoint lists its fields by name in its @stat decorator, and the catalog
takes the type, unit and description from here. A new field name goes here
first, or the endpoint passes a dict instead of a name.
"""


def f(type, unit=None, description=""):
    out = {"type": type, "description": description}
    if unit:
        out["unit"] = unit
    return out


SERIES = {"t": f("date", description="first day of the bucket"),
          "listens": f("integer", "listens")}

FIELDS = {
    # Identity of a track, album or artist
    "id": f("string", description="Tidal id of the track, album or artist"),
    "title": f("string", description="track or album title"),
    "name": f("string", description="artist name"),
    "version": f("string", description="track version, such as Remastered"),
    "artist_names": f("string[]", description="artist names in credit order"),
    "album_id": f("string", description="Tidal album id"),
    "album_title": f("string"),
    "image": f("url", description="album cover or artist picture, may be null"),
    "release_date": f("date"),
    "duration_ms": f("integer", "ms", "track length"),
    # Measures
    "listens": f("integer", "listens", "plays that count as listens, or all plays with count=all"),
    "minutes": f("number", "minutes", "minutes played in the counted plays"),
    "plays": f("integer", "plays", "all playback attempts, listens and skips included"),
    "skips": f("integer", "skips", "plays skipped before they counted as a listen"),
    "skip_rate": f("number", "ratio", "skips divided by plays, 0 to 1"),
    "share": f("number", "ratio", "share of the total, 0 to 1"),
    "first_played": f("date", description="first date with a counted play in the period"),
    "last_played": f("date", description="last date with a counted play in the period"),
    "active_days": f("integer", "days", "days with at least one counted play"),
    "days": f("integer", "days", "days in the period"),
    "tracks": f("integer", "tracks", "different tracks"),
    "artists": f("integer", "artists", "different artists"),
    "albums": f("integer", "albums", "different albums"),
    "minutes_per_day": f("number", "minutes", "minutes divided by days in the period"),
    "previous": f("object", description="the same fields for the previous period of equal length, null for period=all"),
    # Time series
    "series": {**f("array", description="listens per bucket over the period, zero-filled"), "items": SERIES},
    "t": f("date", description="first day of the bucket"),
    "date": f("date"),
    "weekday": f("integer", "ISO weekday", "1 is Monday, 7 is Sunday"),
    "hour": f("integer", "hour", "0 to 23, Helsinki time"),
    # Trends
    "previous_listens": f("integer", "listens", "listens in the previous period of equal length"),
    "change": f("integer", "listens", "listens minus previous_listens"),
    "change_pct": f("number", "percent", "change relative to previous_listens, null when that is 0"),
    # Skip positions
    "from_pct": f("integer", "percent", "bucket start, as a share of the track"),
    "to_pct": f("integer", "percent", "bucket end, as a share of the track"),
    # Discovery
    "new_tracks": f("integer", "tracks", "tracks first heard in the bucket"),
    "new_artists": f("integer", "artists", "artists first heard in the bucket"),
    "new_albums": f("integer", "albums", "albums first heard in the bucket"),
    # Streaks
    "current_days": f("integer", "days", "length of the streak that includes today or yesterday"),
    "current_start": f("date", description="first day of the current streak, null without one"),
    "longest_days": f("integer", "days", "longest streak inside the period"),
    "longest_start": f("date"),
    "longest_end": f("date"),
    # Breakdown
    "value": f("string", description="the value of the field the breakdown groups by, \"unknown\" when missing"),
    # Item detail
    "timeline": {**f("array", description="counted plays per bucket, zero-filled"),
                 "items": {"t": f("date"), "listens": f("integer", "listens"),
                           "minutes": f("number", "minutes"), "skips": f("integer", "skips")}},
    "top_tracks": {**f("array", description="the item's most played tracks in the period"),
                   "items": {"id": f("string"), "title": f("string"),
                             "listens": f("integer", "listens"), "minutes": f("number", "minutes")}},
}

FIELDS.update({
    # Genres and moods
    "genre": f("string", description="genre name in lower case, \"other\" for the rest"),
    "mood": f("string", description="mood from Tidal's tone tags, in lower case"),
    "weighted_listens": f("number", "listens", "listens split evenly among the track's genres or moods"),
    "genres": {**f("array", description="the bucket's genre mix"),
               "items": {"genre": f("string"), "weighted_listens": f("number", "listens"),
                         "share": f("number", "ratio")}},
    "previous_share": f("number", "ratio", "share in the previous period of equal length"),
    "share_change": f("number", "percentage points", "share minus previous_share"),
    "top_genre": f("string", description="the genre with the most listens in the bucket"),
    "top_share": f("number", "ratio", "the top genre's share of the bucket"),
    "genre_count": f("integer", "genres", "different genres"),
    "diversity": f("number", "ratio", "evenness of the genre mix, 0 for one genre, 1 for equal shares"),
    "similarity": f("number", "ratio", "cosine similarity of the genre mix with the previous bucket that had listens"),
    # Sound
    "from_bpm": f("integer", "BPM", "bucket start"),
    "to_bpm": f("integer", "BPM", "bucket end"),
    "popularity": f("number", "ratio", "average Tidal popularity, 0 to 1"),
    # Habits
    "sessions": f("integer", "sessions", "listening sessions that started in the bucket"),
    "average_minutes": f("number", "minutes", "average minutes per session"),
    "new_listens": f("integer", "listens", "listens to tracks first heard in the bucket"),
    "familiar_listens": f("integer", "listens", "listens to tracks heard before the bucket"),
    "new_share": f("number", "ratio", "new_listens divided by all listens in the bucket"),
    "top_artist_share": f("number", "ratio", "share of artist listens that went to the top artist"),
    "top5_artist_share": f("number", "ratio", "share of artist listens that went to the top 5 artists"),
    "repeat_rate": f("number", "listens", "listens per different track"),
})
