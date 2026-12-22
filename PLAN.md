# Musa plan

Musa is a personal iOS Tidal player that logs every play. musa-stats is a Flask server on the macbook that stores the plays, computes statistics and shows them on a web page. Together they replace last.fm without sending listening data to a third party.

Status, 2026-12-02: phases 1 to 5 are built. musa-stats runs on the macbook on port 5007, and Musa 0.4.2 uploads plays to it. Musa 0.5.0 adds crossfade, track and artist radio, an Updates page for releases from followed artists, saved track lists and a Storage page in Settings. The tab order is Home, Search, Library, Stats, Settings, and the app opens on Home.

## Decisions so far

- The iOS app is called Musa. It is a SwiftUI app installed with SideStore on the iPhone 13, which runs iOS 26.5.
- Musa talks to Tidal directly with Tidal's v2 API. Playback, search, playlists and metadata all come from Tidal, so the app needs no server to play music.
- Musa logs in with the device login and client ID that `tidalapi` uses. A client ID registered on developer.tidal.com reportedly gets only 30-second previews.
- musa-stats replaces kuuntelu. It is one Flask app on port 5007 that stores plays, serves the stats API and serves the stats page. Kuuntelu never ran, so no data needs migrating.
- The stats page and the read endpoints answer only the home Wi-Fi and the tailnet, with no login.
- Adding a stats endpoint takes one Python function. The app and the stats page show it without changes of their own.
- The API returns data only. Prebuilt views are optional and sit on top of the data, so any client can draw it however it wants.
- Every play keeps its date, so trends for each track, album and artist can be shown over time.
- Reporting plays to Tidal can be switched on or off, both overall and per artist.
- The code lives in a private GitHub monorepo. GitHub Actions builds an unsigned IPA and publishes it with a SideStore source file to a public repo, `musa-releases`. SideStore shows new versions and installs them with one tap.

## Test results this plan relies on

Tested 2026-12-02 on the macbook with the existing `tidalapi` login:

- `openapi.tidal.com/v2/trackManifests/{id}` returns full-length tracks without DRM. It returns FLAC 16-bit 44.1 kHz, or FLAC 24-bit 48 kHz for hi-res tracks.
- With `manifestType=HLS&uriScheme=HTTPS` the response holds a plain HTTPS playlist URL. The playlist and its segments download without a token, so AVPlayer can open the URL directly.
- The old v1 endpoint that `tidalapi` uses caps this client at 320k AAC.

Confirmed on the iPhone 13 with Musa 0.1.0: device login with `tidalapi`'s client ID works, and AVPlayer plays full-length AAC, FLAC and hi-res FLAC from these playlists. Musa uses its own login code, not the SDK's Auth module.

## Repository layout

```
music-app/                      private GitHub repo
  PLAN.md
  musa/                         iOS app
    project.yml                 XcodeGen spec, so no .xcodeproj is committed
    Musa/
      App/                      app entry, tabs, settings
      Tidal/                    login, v2 API client, models
      Player/                   AVQueuePlayer wrapper, lock screen controls
      Logging/                  play recorder, local queue, uploader
      Stats/                    stats API client and Swift Charts views
    MusaTests/
  musa-stats/                   Flask server
    server.py                   app factory, ingest route, access check
    db.py                       schema and shared query helpers
    stats/                      one file per group of stats endpoints
      __init__.py               the @stat registry and the catalog route
      overview.py               summary, timeline, heatmap, streaks
      top.py                    top lists and trends
      skips.py                  skip stats
      items.py                  track, album and artist detail
    templates/index.html        stats page
    static/                     page JS, CSS, vendored chart library
    tests/
    pyproject.toml, uv.lock
  .github/workflows/
    ios.yml                     build IPA, publish to musa-releases
    stats-tests.yml             run musa-stats tests
musa-releases/                  public GitHub repo
  source.json                   SideStore source
  releases with Musa-<version>.ipa attached
```

On the macbook, musa-stats runs from `~/koodailu-redi/musa-stats` as the user service `musa-stats`. The deploy step copies `musa-stats/` there with rsync and restarts the service.

## musa-stats

### Storage

SQLite in WAL mode. The tables:

- `plays` holds one row per playback attempt. It keeps kuuntelu's tested columns: client-generated `id`, `started_at`, `ended_at`, `ms_played`, `duration_ms`, `track_id`, `isrc`, `end_reason`, `source`, `device`, `quality`, `context`, `events` and `extra`. New columns: `start_position_ms`, `paused_ms`, `shuffle`, `repeat_mode`, `output_route` (speaker, AirPods, Bluetooth device name, CarPlay), `network` (Wi-Fi or cellular) and `reported_to_tidal`.
- At ingest the server also stores each play's date, hour and weekday in Europe/Helsinki time, in `local_date`, `local_hour` and `local_weekday`. SQLite has no time zone support, so computing these once at ingest keeps every query simple and correct across daylight saving time changes. `local_date` is indexed together with `track_id`, so the play dates of any track come back quickly.
- `tracks`, `albums`, `artists` and `track_artists` hold Tidal metadata, normalized. Musa sends a metadata snapshot with each play and the server upserts it. The raw Tidal JSON is kept in a `raw` column, so new stats can use fields the schema doesn't name yet.

Fields the client sends that the server doesn't know still go into `extra`, as in kuuntelu.

### Counting rules

- A play counts as a listen when `ms_played` is at least 30 seconds, and at least half the track or 4 minutes. This is last.fm's rule.
- A skip is a play that ended with `skipped_next` or `skipped_prev` before it counted as a listen.
- Days and weeks follow Europe/Helsinki time.
- Every stat can also be computed from all plays, with `count=all`, so skips can be studied.

### Access

- `POST /api/plays` needs the bearer token, as in kuuntelu.
- The page and all `GET` endpoints answer only requests from the home LAN (192.168.1.0/24), the tailnet (100.64.0.0/10) and localhost. Other addresses get 403. The browser needs no login.

### Adding endpoints

Each stats endpoint is one decorated function. The decorator registers the route, parses and checks the shared parameters, and adds the endpoint to the catalog. The `view` argument is optional:

```python
@stat(
    "top-tracks",
    title="Top tracks",
    params={"by": ["listens", "minutes"], "limit": int},
    view=BarList(label="title", value="listens", image="image"),  # optional
)
def top_tracks(q: Query, by="listens", limit=20):
    return q.rows(
        f"""SELECT t.id, t.title, t.artist_names, a.image,
                   COUNT(*) AS listens, SUM(p.ms_played) / 60000.0 AS minutes,
                   MIN(p.local_date) AS first_played, MAX(p.local_date) AS last_played
            FROM listens p JOIN tracks t ON t.id = p.track_id
            LEFT JOIN albums a ON a.id = t.album_id
            WHERE {q.where} GROUP BY t.id ORDER BY {by} DESC LIMIT ?""",
        limit,
    )
```

- `Query` holds the resolved period, the time zone and the counting mode. It has helpers for the period's WHERE clause, for zero-filled time buckets and for the standard response shape.
- `listens` is an SQL view over `plays` that applies the counting rules, so a new endpoint can't apply them differently by mistake.
- A new endpoint gets a test by adding one line to a table of endpoint, parameters and expected values that runs against a fixed sample database.

### Data first, prebuilt views optional

The API returns data only. Each endpoint returns the fields that belong to its stat, such as `listens`, `minutes`, `skips`, `first_played` and `last_played`. It doesn't reshape them into chart-specific `label` and `value` pairs. A client draws the data in whatever way it wants.

`GET /api/stats` returns the catalog. For each endpoint it lists the name, title, parameters and every returned field with its type and unit. A client can use the catalog to build its own views, or ignore it.

Prebuilt views are an extra layer on top of the data:

- An endpoint can name a view in its decorator. Each view type is one JavaScript function in `static/views/`: `Tiles`, `BarList`, `Line`, `Bar`, `Heatmap`, `Histogram`, `Donut` and `Calendar`. The view says which fields it draws, for example `BarList(label="title", value="listens")`. One endpoint can have several views, or none.
- `GET /views/<name>?<same parameters>` returns a small standalone page that fetches `/api/stats/<name>` and draws its view. Musa can show it in a web view where no native chart exists yet.
- An endpoint without a view still shows up on the stats page, as a sortable table.
- Adding a view type means adding one JavaScript function. The API doesn't change.

### API

Every stats endpoint takes the same time filter: `period=7d|30d|90d|365d|year|all`, or `from=YYYY-MM-DD&to=YYYY-MM-DD`. Every response repeats the resolved period, so a client can label its view without computing anything:

```json
{
  "period": {"from": "2026-11-02", "to": "2026-12-02", "tz": "Europe/Helsinki"},
  "items": [
    {"id": "20115564", "title": "Get Lucky", "artist_names": ["Daft Punk", "Pharrell Williams", "Nile Rodgers"],
     "image": "https://resources.tidal.com/images/...", "listens": 14, "minutes": 81.2,
     "first_played": "2026-11-03", "last_played": "2026-12-01"}
  ]
}
```

Time series are filled with zeros, so they have no gaps. Items that represent a track, album or artist always have its `id`, a name field and an `image` URL.

| Endpoint | Returns | Prebuilt view, optional |
|---|---|---|
| `POST /api/plays` | Stores a batch and returns the stored ids, as in kuuntelu | |
| `GET /api/plays?limit=&before=` | Recent plays with metadata, newest first, paged | list |
| `GET /api/stats/summary` | Listens, minutes, unique tracks, artists and albums, skip rate, average minutes per day, and the same numbers for the previous period of equal length | stat tiles |
| `GET /api/stats` | The catalog of all stats endpoints | |
| `GET /api/stats/top-{tracks,artists,albums}?by=listens\|minutes&limit=` | Ranked items, each with a weekly sparkline series | bar list |
| `GET /api/stats/trends?group=tracks\|artists\|albums&direction=rising\|falling` | Items whose listens changed most against the previous period of equal length, with both counts, the change and a weekly series | bar list with sparklines |
| `GET /api/stats/{track,artist,album}/{id}/dates` | Every date the item was played, with listens and minutes on each date | calendar or bar |
| `GET /api/stats/timeline?bucket=day\|week\|month` | One item per bucket: `{"t": "2026-11-02", "listens": 21, "minutes": 83.0, "skips": 4}` | line or bar |
| `GET /api/stats/heatmap` | 168 cells: `{"weekday": 1, "hour": 0, "listens": 1, "minutes": 3.5}` | heatmap |
| `GET /api/stats/skips?group=tracks\|artists` | Skip rate per item, with plays and skips | bar list |
| `GET /api/stats/skip-positions` | Histogram of how far into a track skips happen, in 10% buckets | histogram |
| `GET /api/stats/discovery?bucket=month` | New artists and tracks first heard per bucket | bar |
| `GET /api/stats/streaks` | Current and longest daily listening streak | stat tiles |
| `GET /api/stats/breakdown?by=quality\|source\|output_route\|network\|context_type` | Share per value | donut or bar |
| `GET /api/stats/track/{id}`, `/artist/{id}`, `/album/{id}` | Totals, first and last listen, timeline and skip rate for one item | detail screen |

### Stats page

`GET /` serves `templates/index.html`. It reads the catalog and shows one section per endpoint, drawn with that endpoint's prebuilt views or as a table. It calls the same `/api/stats/*` endpoints as the app, so the page and the app always show the same numbers. The chart library is vendored into `static/`, so the page loads without internet access. The page has one period picker for all sections and works on a phone screen.

### Tests

pytest with a temporary database. The tests cover batch ingest and resend, the token check, the address check, the counting rules around the 30 second and 50% limits, period resolution around midnight and daylight saving time, and zero-filled time series.

## Musa

### Tidal

- Login uses the device flow: Musa shows a code, you approve it on link.tidal.com, and Musa stores the tokens in the Keychain and refreshes them. Plan A is the Auth module of Tidal's official `tidal-sdk-ios` package, configured with `tidalapi`'s client ID, secret and scopes `r_usr w_usr w_sub`. Plan B, if the SDK refuses that setup, is about 100 lines of own Swift that call the same two `auth.tidal.com` endpoints.
- Search, playlists, favourites, albums, artists and track metadata come from the v2 API with the same token. The SDK's generated `TidalAPI` module already has typed calls for these.
- To play a track, Musa requests `trackManifests/{id}` with HLS, HTTPS URLs and the formats allowed by the quality setting, and hands the returned URL to AVPlayer.

### Player

Musa uses its own player built on `AVQueuePlayer`, not the SDK's Player module. Its own player gives exact control over the queue and over the numbers the logger needs.

- The queue supports play next, add to queue, shuffle and repeat. Repeat one means repeat once: the track plays one more time, then repeat switches off. The next track's manifest is fetched before the current track ends, for gapless playback.
- Lock screen and Control Center show the track through `MPNowPlayingInfoCenter`. Play, pause, next, previous and seek come in through `MPRemoteCommandCenter`.
- Background playback uses the `audio` background mode in Info.plist. A free Apple ID can sign this, because it isn't an entitlement.
- Musa handles interruptions such as phone calls, and pauses when headphones disconnect.
- The default quality is lossless FLAC on Wi-Fi and 320k AAC on cellular. FLAC uses about 450 MB an hour. Both settings can be changed.

### Reporting plays to Tidal

Tidal's own apps report each stream to Tidal. Tidal pays artists from those reports and uses them for recommendations. Musa reports a play only when the settings allow it:

- Settings has one overall switch, "Report plays to Tidal".
- Each artist page has a three-way setting: follow the overall switch, always report, or never report. An artist set to always or never ignores the overall switch.
- For a track with several artists, the first listed artist's setting decides.
- Settings lists every artist with its own setting, so the overrides can be reviewed in one place.
- The settings are stored in Musa's local database. Each logged play records whether it was reported, in `reported_to_tidal`.

The reports use the event format of the SDK's Player module. Musa sends them with plain URLSession to `https://et.tidal.com/api/events`. Tested 2026-12-02 on the iPhone with `tidalapi`'s client ID: Tidal accepts the reports.

### Logging

- A play recorder watches the player. It records the start time, the start position, time actually played measured with a periodic time observer, pauses, seeks, the end reason, the output route, the network type, shuffle and repeat state, and the context: playlist, album, artist, search, queue or radio.
- Each finished play is written to a local SQLite queue in the app's container before anything is sent. A play that is still running is saved every 10 seconds, so a crash loses at most 10 seconds.
- An uploader sends the queue in batches of up to 500 to `POST /api/plays` when the app opens, every 5 minutes during playback, and when the app goes to the background. It deletes exactly the ids the server returns. If the server can't be reached, plays stay in the queue. Playback never waits for the server.
- Settings has a "pending plays" counter and a "send now" button.

### Stats tab

The Stats tab calls the musa-stats API and draws its own views with Swift Charts, designed for the app rather than copied from the stats page. It reads the catalog, so an endpoint added to the server appears in the tab right away. An endpoint without a native view yet is shown through its prebuilt `/views/` page in a web view, or as a list if it has no prebuilt view. The tab keeps the last response of each endpoint on disk, so it shows the most recent numbers when the macbook can't be reached. Tapping a track, album or artist opens its detail endpoint.

### Server connection

Settings stores the server URL and token in the Keychain. Default URL: `http://100.77.136.80:5007`. Musa sends to `http://192.168.1.72:5007` when it is on the home Wi-Fi. Info.plist needs a local network usage text and an App Transport Security exception for plain HTTP. Tailscale already encrypts the tailnet traffic. Later, `tailscale serve` can give the server an HTTPS name, which removes the exception.

### Look

Since 0.3.0, Musa follows the look of spoti.pw (github.com/skopevoj/spoti.pw), rebuilt from scratch with SwiftUI's iOS 26 Liquid Glass APIs. spoti.pw is under the PolyForm Strict licence, so none of its code is used, only the visual style.

- A floating glass tab bar with Home, Search, Library and Settings. The mini player is the tab bar's bottom accessory.
- Detail pages show the cover full width at the top, fading into a background tinted with the cover's colour.
- Home shows the 6 albums and playlists played last, stored on the phone, then Tidal's mixes and parts of the collection.
- Settings, Appearance has themes. A theme sets the accent colour, the page colour, dark, system or light mode, the font and the cover corners. Each of these can also be changed on its own, and the result saved as a theme. The default theme is Musa: violet on the system's own page colours, in dark mode.
- The accent and page colours can be fixed, picked with a colour picker or taken from the playing track's cover. `ThemeModel.swift` holds the themes and colours.
- A new page uses `MusaList` or `MusaForm` instead of `List` and `Form`, or adds `musaPage()` to its scroll view, so it follows the page colour.
- Appearance also has the size of track rows, names under the tabs, Now Playing's background and lyrics, the order of Home's sections, and the app icon. `musa/scripts/make_icons.py` draws the alternate icons.

### Requirements

- Minimum iOS 26, for the Liquid Glass APIs. Only the iPhone 13, on iOS 26.5, has to run the app.
- Swift packages: `tidal-sdk-ios` (Auth and TidalAPI modules) and GRDB for SQLite.

## Build and release

1. A push of a tag `musa-v<version>` starts `ios.yml` on a GitHub macOS runner.
2. The workflow installs XcodeGen, generates the project and runs `xcodebuild archive` with code signing turned off.
3. It zips `Payload/Musa.app` into `Musa-<version>.ipa`. The build number is the workflow run number.
4. It creates a release in `musa-releases` with the IPA attached. It then adds the new version at the top of `source.json`, with version, build number, date, download URL, size and minimum iOS version, and pushes the file.
5. The workflow pushes to `musa-releases` with a fine-grained GitHub token that can write only to that repo. The token is stored as a secret in the private repo.

You add `https://raw.githubusercontent.com/<you>/musa-releases/main/source.json` to SideStore once. After that, each new tag shows up as an update in SideStore. SideStore needs LocalDevVPN on while it installs, so Tailscale is off for that moment.

The IPA and `source.json` are public. They contain `tidalapi`'s client ID, which is already public in `tidalapi`'s source. The server URL and token are entered in the app's settings, so neither is in the IPA.

## Phases

musa-stats comes first because it doesn't need GitHub. The iOS work starts with its riskiest part, so a dead end shows up before much is built.

1. **musa-stats.** Schema, ingest, counting rules, the endpoint registry, stats API, stats page and tests, using generated sample plays. Deploy on 5007 and remove kuuntelu. Needs no GitHub.
2. **Pipeline and playback test.** Needs `gh`. Create the repos and the workflow. Build a minimal Musa that logs in and plays one track from a hard-coded ID with lock screen controls. Install it through the SideStore source. This proves that FLAC HLS plays on the phone, that the login works with the borrowed client ID, and that SideStore updates work.
3. **Musa player.** Includes the Tidal reporting settings and the check that reports reach Tidal. Search, library, playlists, queue, shuffle and repeat, quality settings, background audio and interruptions.
4. **Musa logging.** Play recorder, local queue and uploader, tested end to end against musa-stats.
5. **Musa stats tab.** Swift Charts views for every endpoint, with the on-disk cache.
6. **Bug hunting releases.** 0.5 and 0.6 are for finding bugs. 0.6 adds downloads of tracks, playlists and albums, then a mixer with presets such as bass boost, which can only process downloaded files.
7. **After that.** Local notifications for new releases and server-side trends, from background refresh, which works without a paid developer account. Lock screen shortcuts and widgets, which need an app extension.
8. **Later, optional.** Make `tidal/play_tidal_enhanced.py` post its plays too, as source `linux-cli`. Import a Tidal GDPR export once you have one. Add offline downloads.

## Cleanup on the macbook when phase 2 deploys

- Delete `~/koodailu-redi/kuuntelu` and `~/.config/systemd/user/kuuntelu.service`.
- Change port 5007 to musa-stats in `routes.txt` and in the port table of `~/.claude/CLAUDE.md`.
- Update the memory file `kuuntelu-project.md` in the macbook's Claude project.

## Open questions

1. GitHub, before phase 2: which account should own the repos? You will install `gh`.
