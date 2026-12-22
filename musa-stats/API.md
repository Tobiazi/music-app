# musa-stats API

musa-stats stores every play Musa logs and answers statistics about them. It listens on port 5007, on the home Wi-Fi and on the tailnet.

All responses are JSON. Errors have the form `{"error": "message"}` with status 400, 401, 403, 404, 405, 413, 500 or 507.

## Access

| Request | Who may send it |
|---|---|
| `POST /api/plays` | Any address, with `Authorization: Bearer <token>` |
| `POST /api/tracks` | Any address, with `Authorization: Bearer <token>` |
| `POST /api/debug/sessions/<id>` | Any address, with `Authorization: Bearer <token>` |
| `POST /api/reset` | The networks in `MUSA_ALLOW`, with `Authorization: Bearer <token>` |
| `GET /health` | Any address |
| Every other request, including the stats page | The networks in `MUSA_ALLOW`, without a token |

The token is in `token.txt` next to `server.py`. The server creates it with mode 0600 on its first run. `MUSA_TOKEN` overrides it.

## Sending plays

`POST /api/plays` stores a batch of up to 1000 plays.

```http
POST /api/plays
Authorization: Bearer <token>
Content-Type: application/json

{"plays": [ <play>, <play>, ... ]}
```

The response lists the stored ids. The client deletes exactly these ids from its queue:

```json
{"stored": ["5f0c2a9e-6a4b-4b8e-9d3c-0e6c1f1d2a77"]}
```

Each play has a client-generated id, so a batch can be sent again after a timeout. A resent play replaces the stored one. If any play in a batch is invalid, the server stores nothing and answers 400 with the reason, such as `play 5f0c...: ms_played must be a number`.

### Play

```json
{
  "id": "5f0c2a9e-6a4b-4b8e-9d3c-0e6c1f1d2a77",
  "started_at": 1764680000.125,
  "ended_at": 1764680249.5,
  "ms_played": 236500,
  "duration_ms": 248000,
  "track_id": "20115564",
  "isrc": "USQX91300108",
  "end_reason": "finished",
  "source": "ios",
  "device": "iPhone 13",
  "quality": "LOSSLESS",
  "start_position_ms": 0,
  "paused_ms": 12000,
  "shuffle": false,
  "repeat_mode": "off",
  "output_route": "AirPods Pro",
  "network": "wifi",
  "reported_to_tidal": true,
  "context": {"type": "album", "id": "20115563", "name": "Random Access Memories"},
  "events": [{"t": 120.5, "type": "pause"}, {"t": 132.5, "type": "play"}],
  "track": { "...": "metadata snapshot, see below" }
}
```

| Field | Type | Required | Meaning |
|---|---|---|---|
| `id` | string, 8 to 64 characters | yes | Client-generated, such as a UUID |
| `started_at` | number | yes | Unix seconds when playback of the track began |
| `ended_at` | number | | Unix seconds when it stopped for any reason |
| `ms_played` | integer | | Audio actually played, without pauses and skipped-over parts |
| `duration_ms` | integer | | Track length. Taken from the snapshot when missing |
| `track_id` | string | yes, unless `track` is sent | Tidal track id. Must equal `track.id` when both are sent |
| `isrc` | string | | Taken from the snapshot when missing |
| `end_reason` | string | | `finished`, `skipped_next`, `skipped_prev`, `stopped` or `error` |
| `source` | string | | The client: `ios`, `linux-cli` |
| `device` | string | | Device name |
| `quality` | string | | Tidal quality: `LOW`, `HIGH`, `LOSSLESS`, `HI_RES_LOSSLESS` |
| `start_position_ms` | integer | | Where in the track playback started |
| `paused_ms` | integer | | Time spent paused during the play |
| `shuffle` | boolean | | Shuffle on or off |
| `repeat_mode` | string | | `off`, `all` or `one` |
| `output_route` | string | | Speaker, AirPods name, Bluetooth device name or CarPlay |
| `network` | string | | `wifi`, `cellular` or `offline` |
| `reported_to_tidal` | boolean | | Whether Musa reported the play to Tidal |
| `context` | object | | Where the play came from. `type` is `album`, `playlist`, `artist`, `search`, `queue` or `radio`. `id` and `name` are optional |
| `events` | list | | Pauses, seeks and other events, in any shape. Stored as JSON |
| `track` | object | | Metadata snapshot of the track |

Any other field goes into the play's `extra` column, so a client can log something new without a server change.

The server computes `local_date`, `local_hour` and `local_weekday` (1 is Monday) from `started_at` in Europe/Helsinki time.

### Metadata snapshot

`track` describes the track as Tidal's v2 API returned it, with its album and artists nested. Its fields use Tidal's attribute names, so the client can copy a v2 track's `attributes` object and add `id`, `album` and `artists`:

```json
{
  "id": "20115564",
  "title": "Get Lucky",
  "version": "Radio Edit",
  "isrc": "USQX91300108",
  "duration": "PT4M8S",
  "explicit": false,
  "bpm": 116,
  "key": "FSharp",
  "keyScale": "MINOR",
  "popularity": 0.81,
  "trackNumber": 8,
  "volumeNumber": 1,
  "mediaTags": ["LOSSLESS", "HIRES_LOSSLESS"],
  "album": {
    "id": "20115563",
    "title": "Random Access Memories",
    "releaseDate": "2013-05-17",
    "barcodeId": "886443927087",
    "numberOfItems": 13,
    "duration": "PT1H14M24S",
    "type": "ALBUM",
    "explicit": false,
    "popularity": 0.7,
    "image": "https://resources.tidal.com/images/.../640x640.jpg",
    "artists": [{"id": "8847", "name": "Daft Punk"}]
  },
  "artists": [
    {"id": "8847", "name": "Daft Punk", "image": "https://resources.tidal.com/images/.../750x750.jpg"},
    {"id": "3618", "name": "Pharrell Williams"},
    {"id": "1593", "name": "Nile Rodgers"}
  ]
}
```

| Object | Fields stored in columns | Notes |
|---|---|---|
| track | `id` (required), `title`, `version`, `isrc`, `duration` (ISO 8601) or `duration_ms`, `explicit`, `bpm`, `key`, `keyScale`, `popularity`, `trackNumber`, `volumeNumber` | |
| album | `id` (required), `title`, `releaseDate`, `barcodeId`, `image`, `explicit`, `numberOfItems`, `duration`, `type`, `popularity`, `artists` | Without `artists`, the album takes the artists of the first track seen from it |
| artist | `id` (required), `name`, `image`, `popularity` | List them in credit order |

- `image` is a URL the client picks from Tidal's artwork, such as the 640x640 album cover and the 750x750 artist picture. Tidal v2 returns artwork through the `coverArt` and `profileArt` relationships, not as attributes.
- The server keeps each object as received in a `raw` JSON column, so later stats can use fields the schema doesn't name yet. Unknown fields such as `mediaTags` are kept there.
- A snapshot updates the stored metadata. A field the snapshot leaves out keeps its stored value. A sent `artists` list replaces the track's artist list.
- Sending the snapshot with every play is fine. A play without one still counts, and its track shows its id until a snapshot arrives.

## Track details

Genres, moods, tempo, key, popularity and the album's release date are not in Musa's track lists. Musa looks a track up on Tidal when it starts playing or is downloaded and puts the answer into the play's snapshot. The phone keeps it only until the play is sent, or for as long as the track is downloaded, with `genres`, `toneTags` and `detailsStatus` as described below. A play whose snapshot has `genres` marks its track as done.

When the lookup fails, the play goes without. To catch up on those tracks and on plays from before Musa sent details, Musa asks which played tracks still lack them after each upload, looks those up and sends them:

`GET /api/tracks/missing-details?limit=100` lists the ids of played tracks whose details were never sent, most recently played first: `{"ids": ["20115564", ...]}`. `limit` is 1 to 1000.

`POST /api/tracks` stores a batch of up to 1000 track snapshots and marks each track as done. A snapshot, here or in a play, has the fields of the metadata snapshot above, plus:

| Field | Type | Meaning |
|---|---|---|
| `genres` | list of strings, or objects with `genreName` or `name` | The track's genres, or its album's when the track has none. Stored in lower case without repeats |
| `toneTags` | list of strings | Tidal's moods for the track |
| `detailsStatus` | string | What the lookup found: `complete` (at least one genre), `no_genres` (Tidal has the track but no genre for it or its album) or `not_found` (Tidal didn't return the track) |

```json
{"tracks": [{"id": "20115564", "genres": ["pop", "dance"], "toneTags": ["Happy"], "bpm": 116,
             "key": "FSharp", "keyScale": "MINOR", "popularity": 0.81,
             "album": {"id": "20115563", "releaseDate": "2013-05-17"}}]}
```

`GET /api/tracks/details-status` counts the played tracks by `detailsStatus`, plus `missing` for tracks not looked up yet and `unknown` for tracks sent without a status: `{"complete": 940, "no_genres": 31, "not_found": 2, "missing": 20, "unknown": 0}`.

The answer lists the stored ids: `{"stored": ["20115564"]}`. Sent genres and moods replace the stored ones. A play's snapshot without genres leaves them alone. A snapshot marked `not_found` doesn't replace details found before, since Tidal sometimes leaves a track out of one answer. A track Tidal no longer has can be sent as just `{"id": "..."}`, which marks it done with no genres.

## Resetting

`POST /api/reset` deletes every play and the track, album, artist, genre and mood rows. It needs the token and a home network or tailnet address. Before deleting, the server copies the database to `backups/musa-stats-<UTC time>.db` next to it. To undo a reset, stop the service, delete `musa-stats.db-wal` and `musa-stats.db-shm` if they exist, and copy that file over `musa-stats.db`.

The answer is `{"deleted": <plays deleted>, "backup": "<file name>"}`.

## Counting rules

- A play counts as a listen when `ms_played` is at least 30 seconds, and at least half of `duration_ms` or 4 minutes. Without a known duration, only the 30 second limit applies.
- A skip is a play that ended with `skipped_next` or `skipped_prev` before it counted as a listen.
- Days, hours and weeks follow Europe/Helsinki time. Weeks start on Monday.
- `count=all` makes a stat count every play instead of only listens. Skip stats always read every play.

The SQL views `listens` and `all_plays` apply these rules. Every stat reads one of them.

## Recent plays

`GET /api/plays?limit=50&before=<unix seconds>&after_id=<play id>` returns plays newest first, with metadata. `limit` is 1 to 500. For the next page, pass the response's `next_before` as `before` and `next_after_id` as `after_id`. Plays that started at the same moment are ordered by id, and `after_id` keeps the next page from skipping them. Both are null when no more plays follow. When the last page is exactly full, one empty page comes after it.

```json
{
  "tz": "Europe/Helsinki",
  "items": [
    {"id": "5f0c...", "started_at": 1764680000.125, "ended_at": 1764680249.5, "local_date": "2025-12-02",
     "local_time": "14:53", "ms_played": 236500, "duration_ms": 248000, "end_reason": "finished",
     "is_listen": true, "is_skip": false, "track_id": "20115564", "title": "Get Lucky", "version": "Radio Edit",
     "artist_names": ["Daft Punk", "Pharrell Williams", "Nile Rodgers"], "album_id": "20115563",
     "album_title": "Random Access Memories", "image": "https://...", "source": "ios", "device": "iPhone 13",
     "quality": "LOSSLESS", "output_route": "AirPods Pro", "network": "wifi",
     "context": {"type": "album", "id": "20115563"}}
  ],
  "next_before": 1764680000.125,
  "next_after_id": "6f1c0e2a-…"
}
```

## Stats

### Shared parameters

Every stats endpoint takes these:

| Parameter | Values | Default |
|---|---|---|
| `period` | `7d`, `30d`, `90d`, `365d`, `year` (1 January to today), `all` (first play to today) | `30d`, or `all` for the item endpoints |
| `from`, `to` | `YYYY-MM-DD`, both inclusive, instead of `period`. A missing `to` is today; a missing `from` is the first play | |
| `count` | `listens` or `all` | `listens` |

`7d` is today and the 6 days before it. Today is the current date in Helsinki.

### Response shape

```json
{
  "period": {"name": "30d", "from": "2026-11-03", "to": "2026-12-02", "days": 30, "tz": "Europe/Helsinki",
             "count": "listens", "previous": {"from": "2026-10-04", "to": "2026-11-02"}},
  "kind": "track",
  "series_bucket": "day",
  "items": [ ... ]
}
```

- `period` repeats the resolved period. `previous` is the period of equal length just before it, or null for `period=all`.
- `items` holds a list. Endpoints that return one object have `item` instead.
- `kind` is `track`, `album` or `artist` when the items are those, so a client knows which detail endpoint to open for an item's `id`.
- `bucket` or `series_bucket` names the size of time buckets, `day`, `week` or `month`. A bucket is named by its first day. The first and last bucket can reach outside the period; only plays inside the period count.
- Time series are zero-filled, so every bucket is present.
- Every track, album or artist item has `id`, a name field (`title` for tracks and albums, `name` for artists) and `image`, which may be null.

### Catalog

`GET /api/stats` lists every endpoint with its title, description, parameters, returned fields (type, unit and description) and prebuilt views. A client can build its own views from the catalog. An endpoint added to the server appears there right away.

```json
{
  "tz": "Europe/Helsinki",
  "shared_params": {"period": {...}, "from": {...}, "to": {...}, "count": {...}},
  "endpoints": [
    {"name": "top-tracks", "title": "Top tracks", "description": "The most played tracks, ...",
     "path": "/api/stats/top-tracks", "view_path": "/views/top-tracks", "path_params": [],
     "params": {"by": {"type": "string", "choices": ["listens", "minutes"], "default": "listens"},
                "limit": {"type": "integer", "default": 20}},
     "default_period": "30d", "counting": true, "returns": "items", "kind": "track",
     "fields": {"listens": {"type": "integer", "unit": "listens", "description": "..."}, ...},
     "views": [{"type": "BarList", "label": "title", "sub": "artist_names", "value": "listens",
                "image": "image", "spark": "series"}]}
  ]
}
```

Field types are `string`, `string[]`, `integer`, `number`, `date`, `url`, `object` and `array`. An `array` field lists the fields of its elements under `items`. Units include `listens`, `minutes`, `plays`, `skips`, `days`, `ms`, `ratio` (0 to 1) and `percent`.

### Endpoints

| Endpoint | Own parameters | Returns |
|---|---|---|
| `summary` | | `item`: `listens`, `minutes`, `tracks`, `artists`, `albums`, `plays`, `skips`, `skip_rate`, `active_days`, `minutes_per_day`, and `previous` with the same fields for the previous period |
| `timeline` | `bucket=auto\|day\|week\|month` | One item per bucket: `t`, `listens`, `minutes`, `plays`, `skips`. `auto` picks days up to 31 days, weeks up to 400 days, then months |
| `heatmap` | | 168 items, Monday 00 first: `weekday` (1 is Monday), `hour`, `listens`, `minutes` |
| `streaks` | | `item`: `current_days`, `current_start`, `longest_days`, `longest_start`, `longest_end`, `active_days`, `days`. The current streak ends today or yesterday and ignores the period |
| `discovery` | `bucket=auto\|day\|week\|month` | Per bucket: `t`, `new_tracks`, `new_artists`, `new_albums` heard for the first time ever |
| `breakdown` | `by=quality\|source\|output_route\|network\|context_type\|device\|end_reason\|repeat_mode` | Per value: `value` ("unknown" when missing), `listens`, `minutes`, `share` |
| `top-tracks` | `by=listens\|minutes`, `limit` (20, at most 500) | Tracks with `listens`, `minutes`, `first_played`, `last_played` and a zero-filled `series` of listens per bucket |
| `top-artists` | same | Artists. A track with several artists counts for each of them |
| `top-albums` | same | Albums |
| `trends` | `group=tracks\|artists\|albums`, `direction=rising\|falling`, `limit` (10) | Items with `listens`, `previous_listens`, `change`, `change_pct` and a `series` over both periods. Empty for `period=all` |
| `skips` | `group=tracks\|artists\|albums`, `min_plays` (3), `limit` (20) | Items with `plays`, `skips`, `listens`, `skip_rate`, highest skip rate first |
| `skip-positions` | | 10 items: `from_pct`, `to_pct`, `skips`, `share`. The position is `start_position_ms + ms_played` as a share of the track |
| `top-genres`, `top-moods` | `limit` (20) | Genres or moods with `weighted_listens`, `minutes`, `share` and a `series`. A listen is split evenly among its track's genres, so shares add up to 1. `coverage` is the share of listens whose track has a genre |
| `genre-timeline` | `bucket`, `top` (6) | Per bucket: `t`, `weighted_listens` and `genres`, a list of `genre`, `weighted_listens`, `share` for the period's top genres and "other". `genres` at the top level lists the names in order |
| `genre-trends` | `direction=rising\|falling`, `limit` (10) | Genres with `share`, `previous_share` and `share_change` in percentage points against the previous period. Empty for `period=all` |
| `taste-shifts` | `bucket` | Per bucket: `top_genre`, `top_share`, `genre_count`, `diversity` (0 for one genre, 1 for even shares) and `similarity` (cosine similarity of the genre mix with the last bucket that had listens). `switches` lists `t`, `from` and `to` where the top genre changed; `average_similarity` covers the period |
| `release-years` | `by=decade\|year` | Per decade or year of the album's release: `value`, `listens`, `minutes`, `share`. `median_year` is the middle release year |
| `tempo` | | 15 items: `from_bpm`, `to_bpm`, `listens`, `share` in 10 BPM buckets from 50 to 200. `average_bpm` |
| `keys` | | Per key such as "F♯ minor": `value`, `listens`, `minutes`, `share`. `minor_share` |
| `popularity` | `bucket` | Per bucket: `popularity`, the average Tidal popularity from 0 to 1, and `listens`. `average` covers the period |
| `variety` | | `item`: `listens`, `tracks`, `artists`, `genre_count`, `top_artist_share`, `top5_artist_share`, `repeat_rate` (listens per track) and `diversity` |
| `hours`, `weekdays` | | 24 or 7 items: `hour` or `weekday`, `listens`, `minutes`, `share` |
| `sessions` | `bucket` | Per bucket: `sessions`, `minutes`, `average_minutes`. A session is a run of plays with at most 20 minutes between them. `total`, `average_minutes`, `longest_minutes` and `longest_date` cover the period |
| `familiarity` | `bucket` | Per bucket: `new_listens` to tracks first heard in the bucket, `familiar_listens` and `new_share` |
| `on-repeat` | `limit` (10) | Tracks with the most listens in one day, each on its busiest day: track fields, `date`, `listens` |
| `track/<id>`, `album/<id>`, `artist/<id>` | | `item`: metadata, `listens`, `minutes`, `plays`, `skips`, `skip_rate`, `first_played`, `last_played`, `active_days`, a zero-filled `timeline` of `t`, `listens`, `minutes`, `skips`, and for albums and artists `top_tracks`. 404 for an unknown id |
| `track/<id>/dates`, `album/<id>/dates`, `artist/<id>/dates` | | Every date with a play: `date`, `listens`, `minutes` |

All paths start with `/api/stats/`.

## Prebuilt views

Views are optional. Each endpoint can name views in the catalog, and each view type is one JavaScript function in `static/views/`: `Tiles`, `BarList`, `Line`, `Bar`, `Heatmap`, `Histogram`, `Donut`, `Calendar`, `Stack` and `Table`.

`GET /views/<endpoint>?<parameters>` returns a standalone page that fetches the endpoint with the same parameters and draws its views. Musa can show it in a web view where it has no native chart yet. Extra parameters for the page:

- `view=<index or type>` draws only that view.
- `theme=light` or `theme=dark` overrides the system color scheme.
- `bare=1` leaves out the title.

Tapping an item on a view page opens `/views/<kind>/<id>`.

`GET /` is the stats page. It reads the catalog and shows one section per endpoint, with its views and a sortable table.

## Adding an endpoint

Add a decorated function to a module in `stats/`. A new module there is imported automatically.

```python
from .core import BarList, Query, stat

@stat(
    "top-hours",
    title="Top hours",
    params={"limit": int},
    fields="hour listens minutes",
    view=BarList(label="hour", value="listens"),
)
def top_hours(q: Query, limit=5):
    """The hours of the day with the most listens."""
    return q.rows(
        f"""SELECT p.local_hour AS hour, COUNT(*) AS listens,
                   ROUND(SUM(p.ms_played) / 60000.0, 1) AS minutes
            FROM {q.plays} p WHERE {q.where}
            GROUP BY 1 ORDER BY listens DESC LIMIT ?""",
        limit,
    )
```

- `fields` names the returned fields. Their types and units come from `stats/fields.py`; a new field name goes there, or `fields` is a dict of name to spec.
- `q.plays` is the `listens` view, or `all_plays` with `count=all`. Read `all_plays` with `q.counted` when a query also needs skips.
- `q.where` limits the play alias `p` to the period. `q.between(start, end)` builds the same clause for other dates.
- `q.buckets`, `q.bucket_sql` and `q.fill` build zero-filled time series. `q.info` adds top-level keys to the response.
- `stats/groups.py` has the SQL to group plays by track, album or artist and to attach each item's metadata.
- Return a list for an `items` response, or a dict with `returns="item"`.
- Path parameters go in the name, as in `track/<id>/dates`.

Then add lines for the endpoint to `CASES` in `tests/test_endpoints.py`.

## Running it

```sh
uv sync
uv run pytest
uv run python scripts/sample_data.py --db sample.db   # a year of made-up plays
MUSA_DB=sample.db uv run python server.py              # http://localhost:5007
```

| Variable | Default |
|---|---|
| `MUSA_DB` | `musa-stats.db` next to `server.py` |
| `MUSA_TOKEN` | the contents of `token.txt` |
| `MUSA_PORT` | 5007 |
| `MUSA_ALLOW` | `192.168.1.0/24,100.64.0.0/10,127.0.0.0/8,::1/128`. Set it when the home network is another one |
| `MUSA_HOSTS` | host names the server answers to, besides IP addresses, localhost and `*.ts.net`, separated by commas. `macbook,macbook.local` when unset |
| `MUSA_SESSIONS` | the folder for recorded sessions, `debug-sessions` next to `server.py` |

The sample script refuses a database that holds real plays.

## Recorded sessions

`POST /api/debug/sessions/<id>` stores a session recorded with Musa's developer options as `debug-sessions/<id>.jsonl.gz`. It needs the token, like `POST /api/plays`. The id may have letters, digits, `-` and `_`. With the header `X-Musa-Compression: deflate` the body is raw deflate data. Sending the same id again replaces the file, so Musa can send a recording as it grows. The answer: `{"stored": "<id>", "bytes": 81234, "lines": 412}`. The session format is in `musa/uitest/README.md`.

