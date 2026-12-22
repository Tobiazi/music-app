# UI replay

Plays back a session recorded on the phone in the iOS Simulator on GitHub's
Mac runners, and keeps a screenshot of every step. Musa runs against a fake
Tidal server that answers with the recorded answers, so no Tidal login is
needed and the screens show your own library as it was during the recording.

## Recording

1. In Musa, open Settings, Developer options and turn on Record session. A red
   dot under the notch shows that it records.
2. Use Musa as usual, including whatever shows the bug.
3. Turn Record session off. Musa sends the recording to musa-stats, which
   saves it as `debug-sessions/<id>.jsonl.gz` next to the database.

Musa records:
- Tidal's answers from openapi.tidal.com and api.tidal.com. It doesn't record
  auth.tidal.com, whose answers hold the login tokens, or any request headers.
- musa-stats' answers, so the replay's Stats page has the same widgets and
  heights as the phone's. Plays sent to musa-stats and sent sessions aren't kept.
- Taps, long presses and drags in Musa's window.
- Text typed into Musa's fields, except in Settings, where the stats token is
  typed. Taps on the keyboard aren't seen; the text changes are.
- The screen, after each change, such as `home > album 123 | nowPlaying`.
- The app going to the background and back.

## Replaying

On the PC: `musa/uitest/replay.sh [SESSION_ID] [LIMIT]`. It copies the newest
session (or SESSION_ID) from the macbook, removes the email address and the
signed stream URLs (`scrub.py`), encrypts it, uploads it to the `ui-sessions` release of
this repo and starts `.github/workflows/ui-replay.yml`. LIMIT replays only the
first steps, which saves Mac minutes.

The workflow:
- turns the session into steps (`prepare.py`);
- starts `fake_tidal.py`, which also answers Musa's musa-stats requests from
  the recording, and musa-stats with a year of sample plays for anything the
  recording lacks;
- boots a simulator with the phone's screen size (`simulator.py`);
- installs Musa with the recorded settings and runs `MusaUITests/ReplayTests`,
  which taps, drags and types as recorded and screenshots each step.

Before each step the test reads the screen's name, which Musa shows to the
test in test mode, and compares it with the recorded one. When the replay went
to another tab, it taps its way back. A screenshot named "(DRIFTED, showing
...)" started on another screen than on the phone, so it doesn't show what the
recording did.

The artifact `replay-<session>` has the screenshots, named by step, kind and
screen, `requests.jsonl` with how each Tidal request was answered (`missing`
means the replay asked for something the recording doesn't have), the server
logs and Musa's system log.

The repo is public, so the artifact is one file, encrypted with the key in
`~/.config/musa/replay-key`. Get it with `gh run download <run-id> -D <folder>`
and open it with `musa/uitest/replay.sh --open <folder>/replay-<session>/replay.tar.gz.enc`.
Names that the scrub can't find itself go in `~/.config/musa/replay-names`, one
per line.

## Session format

One JSON object per line. Every entry has `kind` and `t`, the seconds since
the recording started.

| kind | fields |
|---|---|
| start | `id`, `app`, `build`, `system`, `model`, `width`, `height`, `scale`, `safeArea` (top, left, bottom, right), `timeZone`, `locale`, `date`, `screen`, `userId`, `countryCode`, `defaults` (Musa's UserDefaults as a base64 binary plist) |
| launch | the same as start, when Musa started again during a recording |
| http | `method`, `url`, `status`, `contentType`, `ms`, `body` or `bodyBase64`, `requestBody` for writes, `error` when the request failed |
| tap, longPress | `x`, `y` in points, `duration`, `label` when UIKit knows one, `cancelled` when something else took the touch over, such as a menu opened by a long press |
| drag | the same, plus `points`: `[x, y, seconds]` about 30 times a second |
| text | `text`, the field's whole text after a change |
| textEnd | a field stopped editing |
| screen | `screen` |
| phase | `phase`: active, inactive or background |

## Tests

`uv run --with pytest pytest musa/uitest -q`
