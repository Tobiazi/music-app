"""Turns a recorded session into the steps the replay test performs.

Writes into --out:
  events.json    the recorded screen size and the steps: tap, longPress, drag,
                 text, submit, background, foreground and relaunch, each with
                 the pause before it and the screen it was recorded on
  defaults.plist Musa's settings at the start of the recording
Prints lines for $GITHUB_ENV: MUSA_USER_ID, MUSA_COUNTRY and DEVICE_CANDIDATES,
the simulators with the recorded screen size, best first.

Usage: python3 prepare.py SESSION --out DIR [--limit N]
"""
import argparse
import base64
import json
import plistlib
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sessionfile  # noqa: E402

# Screen sizes in points and the simulators that have them.
DEVICES = {
    (375, 812): ["iPhone 13 mini", "iPhone 12 mini"],
    (390, 844): ["iPhone 13", "iPhone 14", "iPhone 16e", "iPhone 13 Pro"],
    (393, 852): ["iPhone 16", "iPhone 15", "iPhone 15 Pro", "iPhone 14 Pro"],
    (402, 874): ["iPhone 17", "iPhone 17 Pro", "iPhone 16 Pro"],
    (420, 912): ["iPhone Air"],
    (428, 926): ["iPhone 14 Plus", "iPhone 13 Pro Max"],
    (430, 932): ["iPhone 16 Plus", "iPhone 15 Plus", "iPhone 15 Pro Max", "iPhone 14 Pro Max"],
    (440, 956): ["iPhone 17 Pro Max", "iPhone 16 Pro Max"],
}
FALLBACK = ["iPhone 17", "iPhone 16", "iPhone 16e"]

ACTIONS = {"tap", "longPress", "drag"}


def build_events(entries):
    """The replay steps. A run of text changes becomes one step with the final
    text. A field that stopped editing without a tap just before it was left
    with the keyboard's return key, which becomes a submit step."""
    events = []
    screens = []
    screen = ""
    last_t = 0.0
    pending_text = None
    last_kind = None
    in_background = False

    def add(kind, entry, **fields):
        nonlocal last_t
        t = entry.get("t", last_t)
        events.append({"index": len(events) + 1, "kind": kind, "gap": round(max(t - last_t, 0), 3),
                       "screen": screen, "t": t, **fields})
        last_t = t

    def screen_at(t):
        """The screen showing at `t`. A drag or long press is recorded when it
        ends, and may have changed the screen before that."""
        return next((name for at, name in reversed(screens) if at <= t), screens[0][1] if screens else "")

    def flush_text():
        nonlocal pending_text
        if pending_text is not None:
            entry, text = pending_text
            add("text", entry, text=text, screen=screen_at(entry.get("t", last_t)))
            pending_text = None

    for entry in entries:
        kind = entry.get("kind")
        if kind == "screen":
            screen = entry.get("screen", screen)
            screens.append((entry.get("t", last_t), screen))
        elif kind in ACTIONS:
            flush_text()
            fields = {k: entry[k] for k in ("x", "y", "duration", "points", "label") if k in entry}
            # A touch that something else took over without moving was a long
            # press that opened a menu. Recordings from 0.7.1 have no length
            # for it, so the press lasts long enough to open one.
            if kind == "tap" and entry.get("cancelled") and entry.get("duration", 0) < 0.05:
                kind = "longPress"
                fields["duration"] = 0.8
            add(kind, entry, screen=screen_at(entry.get("t", last_t) - entry.get("duration", 0)), **fields)
        elif kind == "text":
            pending_text = (entry, entry.get("text", ""))
        elif kind == "textEnd":
            if last_kind == "text":
                flush_text()
                add("submit", entry)
            else:
                flush_text()
        elif kind == "phase":
            phase = entry.get("phase")
            if phase == "background" and not in_background:
                flush_text()
                add("background", entry)
                in_background = True
            elif phase == "active" and in_background:
                add("foreground", entry)
                in_background = False
        elif kind == "launch":
            flush_text()
            add("relaunch", entry)
            in_background = False
        if kind not in ("http", "screen"):
            last_kind = kind
    flush_text()
    return events


def device_candidates(header):
    size = (round(header.get("width", 0)), round(header.get("height", 0)))
    names = DEVICES.get(size, [])
    return names + [name for name in FALLBACK if name not in names]


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("session")
    parser.add_argument("--out", required=True)
    parser.add_argument("--limit", type=int, default=0, help="keep only the first N steps; 0 keeps all")
    args = parser.parse_args()

    entries = sessionfile.read(args.session)
    header = next((e for e in entries if e.get("kind") == "start"), None)
    if header is None:
        sys.exit("The session has no start entry.")
    events = build_events(entries)
    if args.limit > 0:
        events = events[:args.limit]

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "events.json").write_text(json.dumps({
        "width": header.get("width", 390),
        "height": header.get("height", 844),
        "events": events,
    }, indent=1))
    defaults = {}
    if header.get("defaults"):
        defaults = plistlib.loads(base64.b64decode(header["defaults"]))
    # The replay's musa-stats runs on the CI machine; the app takes its address
    # from the launch environment, so the recorded addresses would only confuse.
    for key in ("stats.homeAddress", "stats.remoteAddress"):
        defaults.pop(key, None)
    # The replay itself doesn't record.
    for key in [k for k in defaults if k.startswith("developer.session.")]:
        defaults.pop(key)
    (out / "defaults.plist").write_bytes(plistlib.dumps(defaults, fmt=plistlib.FMT_BINARY))

    print(f"MUSA_USER_ID={header.get('userId', 0)}")
    print(f"MUSA_COUNTRY={header.get('countryCode', 'FI')}")
    print(f"DEVICE_CANDIDATES={','.join(device_candidates(header))}")
    print(f"Steps: {len(events)}, screen {header.get('width')}x{header.get('height')}, "
          f"Musa {header.get('app')} ({header.get('build')}) on iOS {header.get('system')}", file=sys.stderr)


if __name__ == "__main__":
    main()
