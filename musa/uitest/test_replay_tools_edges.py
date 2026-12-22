"""Edge cases of the release and replay scripts."""
import gzip
import json
import os
import plistlib
import random
import re
import subprocess
import sys
import threading
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import export_shots  # noqa: E402
import fake_tidal  # noqa: E402
import prepare  # noqa: E402
import sessionfile  # noqa: E402

UPDATE = HERE.parent / "scripts" / "update_source.py"
API = "https://openapi.tidal.com"
ME = {"kind": "http", "t": 0, "url": f"{API}/v2/users/me", "status": 200,
      "body": json.dumps({"data": {"attributes": {"firstName": "Tobiaksen", "lastName": "Van Halen"}}})}


# update_source.py

def publish(folder, version, build):
    ipa = folder / "Musa.ipa"
    with zipfile.ZipFile(ipa, "w") as archive:
        archive.writestr("Payload/Musa.app/Info.plist", plistlib.dumps(
            {"MinimumOSVersion": "26.0", "NSLocalNetworkUsageDescription": "stats"}))
        archive.writestr("Payload/Musa.app/PlugIns/W.appex/Info.plist", plistlib.dumps({"MinimumOSVersion": "99.0"}))
    source = folder / "source.json"
    result = subprocess.run([sys.executable, str(UPDATE), str(source), "--version", version, "--build", str(build),
                             "--ipa", str(ipa), "--download-url", f"https://x.test/ipa/Musa-{version}-{build}.ipa"],
                            capture_output=True, text=True)
    app = json.loads(source.read_text())["apps"][0] if source.exists() else {"versions": []}
    return result, app


def test_source_lists_the_newest_three_builds_with_size_and_date(tmp_path):
    for version, build in [("0.8.0", 9), ("0.9.0", 10), ("0.10.0", 11), ("0.10.1", 12)]:
        result, app = publish(tmp_path, version, build)
        assert result.returncode == 0, result.stderr
    assert [v["version"] for v in app["versions"]] == ["0.10.1", "0.10.0", "0.9.0"]
    assert result.stdout.split() == ["Musa-0.10.1-12.ipa", "Musa-0.10.0-11.ipa", "Musa-0.9.0-10.ipa"]
    newest = app["versions"][0]
    assert newest["size"] == os.path.getsize(tmp_path / "Musa.ipa")
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", newest["date"])
    assert newest["minOSVersion"] == "26.0"
    assert app["appPermissions"]["privacy"] == {"NSLocalNetworkUsageDescription": "stats"}
    assert (app["version"], app["downloadURL"], app["size"]) == (newest["version"], newest["downloadURL"], newest["size"])


def test_a_rerun_replaces_its_build_and_an_older_build_is_refused(tmp_path):
    publish(tmp_path, "0.9.0", 10)
    result, app = publish(tmp_path, "0.9.0", 10)
    assert result.returncode == 0 and len(app["versions"]) == 1
    result, app = publish(tmp_path, "0.9.1", 9)
    assert result.returncode != 0 and [v["version"] for v in app["versions"]] == ["0.9.0"]


# TOOLS-1
@pytest.mark.parametrize("version", ["0.10.0", "0.9.9", "v0.10.1", "0.10.1 ", "0.10.1-beta"])
def test_a_version_that_isnt_higher_or_isnt_a_version_is_refused(tmp_path, version):
    publish(tmp_path, "0.10.0", 10)
    result, app = publish(tmp_path, version, 11)
    assert result.returncode != 0
    assert [v["version"] for v in app["versions"]] == ["0.10.0"]


# fake_tidal.py

@pytest.fixture
def serve(tmp_path):
    servers = []

    def start(entries):
        path = tmp_path / "s.jsonl"
        path.write_text("\n".join(json.dumps(e) for e in entries))
        server = fake_tidal.make_server(path, port=0)
        servers.append(server)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        return f"http://127.0.0.1:{server.server_address[1]}/openapi.tidal.com"

    yield start
    for server in servers:
        server.shutdown()


def answer(path, body, status=200):
    return {"kind": "http", "t": 1, "method": "GET", "url": API + path, "status": status, "body": json.dumps(body)}


def get(url):
    try:
        with urllib.request.urlopen(url) as response:
            return response.status, json.loads(response.read() or b"null")
    except urllib.error.HTTPError as error:
        return error.code, None


# TOOLS-5
def test_another_page_search_or_id_is_missing_not_near(serve):
    base = serve([
        answer("/v2/items?include=a", {"page": 1, "next": "A"}),
        answer("/v2/items?include=a&page%5Bcursor%5D=A", {"page": 2, "next": "B"}),
        answer("/v2/searchResults?filter%5Bquery%5D=daft", {"found": "daft"}),
        answer("/v2/tracks?filter%5Bid%5D=1&filter%5Bid%5D=2", {"ids": [1, 2]}),
    ])
    assert get(f"{base}/v2/items?include=a&page%5Bcursor%5D=A") == (200, {"page": 2, "next": "B"})
    assert get(f"{base}/v2/items?include=a&page%5Bcursor%5D=B")[0] == 404
    assert get(f"{base}/v2/searchResults?filter%5Bquery%5D=beatles")[0] == 404
    assert get(f"{base}/v2/tracks?filter%5Bid%5D=9")[0] == 404
    # Still near: other options, or some of the same ids.
    assert get(f"{base}/v2/items?include=a,b")[1]["page"] == 1
    assert get(f"{base}/v2/tracks?filter%5Bid%5D=2&filter%5Bid%5D=3")[0] == 200


# TOOLS-6
def test_a_recorded_401_isnt_replayed(serve):
    base = serve([answer("/v2/albums/9", {}, status=401), answer("/v2/albums/9", {"ok": 1}),
                  answer("/v2/albums/8", {}, status=429), answer("/v2/albums/8", {"ok": 1})])
    assert get(f"{base}/v2/albums/9") == (200, {"ok": 1})
    assert [get(f"{base}/v2/albums/8")[0] for _ in range(3)] == [429, 200, 200]


# prepare.py

def random_session(rng):
    entries, t = [], 0.0
    for _ in range(rng.randint(0, 30)):
        t += rng.random()
        kind = rng.choice(["screen", "tap", "longPress", "drag", "text", "text", "textEnd", "phase", "launch", "http"])
        entry = {"kind": kind, "t": round(t, 3)}
        if kind == "screen":
            entry["screen"] = rng.choice(["home", "search", "library"])
        if kind == "text":
            entry["text"] = rng.choice(["", "x", "ä"])
        if kind == "phase":
            entry["phase"] = rng.choice(["active", "inactive", "background"])
        entries.append(entry)
    return entries


def test_every_touch_becomes_one_step_and_background_pairs_up():
    rng = random.Random(3)
    touches = {"tap", "longPress", "drag"}
    for _ in range(2000):
        entries = random_session(rng)
        steps = prepare.build_events(entries)
        assert [s["index"] for s in steps] == list(range(1, len(steps) + 1))
        assert all(s["gap"] >= 0 for s in steps)
        assert sum(s["kind"] in touches for s in steps) == sum(e["kind"] in touches for e in entries)
        away = False
        for step in steps:
            if step["kind"] == "foreground":
                assert away
            away = step["kind"] == "background" or (away and step["kind"] not in ("foreground", "relaunch"))


# TOOLS-8
def test_a_drag_starts_on_the_screen_from_before_it_changed_the_tab():
    steps = prepare.build_events([
        {"kind": "screen", "t": 0.1, "screen": "home"},
        {"kind": "screen", "t": 5.2, "screen": "search"},  # changed while the finger was still down
        {"kind": "drag", "t": 5.5, "duration": 0.8, "x": 300, "y": 400, "points": [[300, 400, 0], [20, 400, 0.8]]},
        {"kind": "tap", "t": 7, "duration": 0.1, "x": 1, "y": 1},
    ])
    assert [s["screen"] for s in steps] == ["home", "search"]


# sessionfile.py

# TOOLS-11
def test_a_line_cut_off_inside_a_letter_is_skipped(tmp_path):
    path = tmp_path / "s.jsonl"
    path.write_bytes('{"kind": "start"}\n{"kind": "text", "text": "ää'.encode()[:-1])
    assert sessionfile.read(path) == [{"kind": "start"}]


# scrub.py

def scrub(tmp_path, *entries):
    source, target = tmp_path / "in.jsonl", tmp_path / "out.jsonl.gz"
    source.write_text("\n".join(json.dumps(e) for e in [{"kind": "start", "t": 0}, ME, *entries]))
    result = subprocess.run([sys.executable, str(HERE / "scrub.py"), str(source), str(target)], capture_output=True, text=True)
    return result, gzip.decompress(target.read_bytes()).decode() if target.exists() else None


# TOOLS-7
def test_a_name_typed_letter_by_letter_leaves_no_beginnings(tmp_path):
    typed = [{"kind": "text", "t": i, "text": "Tobiaksen"[:i]} for i in range(1, 10)]
    result, text = scrub(tmp_path, *typed, {"kind": "textEnd", "t": 10})
    assert result.returncode == 0, result.stderr
    assert "Tobia" not in text
    steps = prepare.build_events([json.loads(line) for line in text.splitlines()])
    assert [(s["kind"], s.get("text")) for s in steps] == [("text", "Test"), ("submit", None)]


# TOOLS-10
@pytest.mark.parametrize("entry", [
    {"url": f"{API}/v2/p?o=Van+Halen"},
    {"url": f"{API}/v2/p?o=Van%2520Halen"},
    {"requestBody": "a=1&name=Van+Halen"},
    {"body": json.dumps({"h": "https://x.test/a?signature=Van_Secret"})},
    {"body": json.dumps({"h": "https://x.test/a?se=1&sig=Van_Secret"})},
])
def test_other_encodings_and_signatures_dont_get_through(tmp_path, entry):
    result, text = scrub(tmp_path, {"kind": "http", "t": 1, "url": f"{API}/v2/p", "status": 200, **entry})
    # Replacing it and refusing the session are both fine.
    assert result.returncode != 0 or not re.search(r"Van(\+|%2520|_)", text)


# export_shots.py

# TOOLS-12
def test_a_screenshot_named_after_a_label_with_a_slash_is_exported(tmp_path, monkeypatch):
    names = ["0001 tap [AC/DC] on home", "0002 tap [Mr. X] on home"]

    def run(command, **_):
        if command[0] == "xcrun":
            raw = Path(command[command.index("--output-path") + 1])
            (raw / "manifest.json").write_text(json.dumps([{"attachments": [
                {"exportedFileName": f"{i}.png", "suggestedHumanReadableName": f"{name}_0_12345678-1234-1234-1234-123456789ABC.png"}
                for i, name in enumerate(names)]}]))
        else:
            Path(command[-1]).write_text("jpg")

    monkeypatch.setattr(export_shots.subprocess, "run", run)
    monkeypatch.setattr(sys, "argv", ["export_shots.py", "r.xcresult", str(tmp_path / "out")])
    export_shots.main()
    assert sorted(p.name for p in (tmp_path / "out").iterdir()) == ["0001 tap [AC_DC] on home.jpg", "0002 tap [Mr. X] on home.jpg"]


# replay.sh

def replay_sh(tmp_path, *args, **env):
    """Runs replay.sh with stand-ins for every program that leaves this machine."""
    stubs, home = tmp_path / "bin", tmp_path / "home"
    stubs.mkdir(exist_ok=True)
    home.mkdir(exist_ok=True)
    (stubs / "gh").write_text(f'#!/bin/bash\n[ "$1" = secret ] || exit 0\n[ -z "$GH_FAILS" ] || exit 1\ncat > "{tmp_path}/secret"\n')
    (stubs / "ssh").write_text("#!/bin/bash\nexit 1\n")
    (stubs / "scp").write_text("#!/bin/bash\nexit 1\n")
    (stubs / "uv").write_text("#!/bin/bash\nexit 0\n")
    for stub in stubs.iterdir():
        stub.chmod(0o755)
    return subprocess.run([str(HERE / "replay.sh"), *args], cwd=tmp_path, capture_output=True, text=True,
                          env={**os.environ, "HOME": str(home), "PATH": f"{stubs}:{os.environ['PATH']}", **env})


# TOOLS-4
def test_the_secret_is_set_on_the_next_run_when_github_refused_it(tmp_path):
    assert replay_sh(tmp_path, GH_FAILS="1").returncode != 0
    replay_sh(tmp_path)
    assert (tmp_path / "secret").read_text() == (tmp_path / "home/.config/musa/replay-key").read_text()


# TOOLS-9
def test_open_finds_a_file_in_the_folder_it_is_run_from(tmp_path):
    key = tmp_path / "home/.config/musa/replay-key"
    key.parent.mkdir(parents=True)
    key.write_text("secret\n")
    (tmp_path / "shot.jpg").write_text("x")
    subprocess.run(["bash", "-c", "tar -cz shot.jpg | openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt "
                    f"-pass 'file:{key}' -out replay.tar.gz.enc"], cwd=tmp_path, check=True)
    result = replay_sh(tmp_path, "--open", "replay.tar.gz.enc")
    assert result.returncode == 0, result.stderr
    assert (tmp_path / "replay-results/shot.jpg").exists()
