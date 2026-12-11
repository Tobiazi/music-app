"""Tests for the replay scripts. Run: uv run --with pytest pytest musa/uitest -q"""
import base64
import gzip
import json
import plistlib
import subprocess
import sys
import threading
import urllib.request
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import fake_tidal  # noqa: E402
import prepare  # noqa: E402

DEFAULTS = {"theme": "violet", "stats.homeAddress": "http://192.168.1.72:5007"}


def session_lines():
    return [
        {"kind": "start", "t": 0, "width": 390, "height": 844, "userId": 42, "countryCode": "FI",
         "app": "0.7.1", "defaults": base64.b64encode(plistlib.dumps(DEFAULTS, fmt=plistlib.FMT_BINARY)).decode()},
        {"kind": "screen", "t": 0.1, "screen": "home"},
        {"kind": "http", "t": 0.2, "method": "GET", "url": "https://openapi.tidal.com/v2/albums/1?include=items&countryCode=FI",
         "status": 200, "body": '{"data": {"id": "1"}}', "contentType": "application/vnd.api+json"},
        {"kind": "http", "t": 0.3, "method": "GET", "url": "https://openapi.tidal.com/v2/userCollections/42?page%5Bcursor%5D=a",
         "status": 200, "body": '{"page": 1}'},
        {"kind": "http", "t": 0.4, "method": "GET", "url": "https://openapi.tidal.com/v2/userCollections/42?page%5Bcursor%5D=a",
         "status": 200, "body": '{"page": 2}'},
        {"kind": "http", "t": 0.5, "method": "GET", "url": "http://192.168.1.72:5007/api/stats/overview?period=30d",
         "status": 200, "body": '{"listens": 5}', "contentType": "application/json"},
        {"kind": "tap", "t": 1.0, "x": 100, "y": 200, "duration": 0.08},
        {"kind": "screen", "t": 1.1, "screen": "home > album 1"},
        {"kind": "drag", "t": 2.5, "x": 200, "y": 700, "duration": 0.3, "points": [[200, 700, 0], [200, 300, 0.3]]},
        {"kind": "tap", "t": 3.0, "x": 50, "y": 800, "duration": 0.05},
        {"kind": "text", "t": 3.5, "text": "da"},
        {"kind": "text", "t": 3.7, "text": "daft"},
        {"kind": "textEnd", "t": 4.0},
        {"kind": "tap", "t": 5.0, "x": 50, "y": 300, "duration": 0.05},
        {"kind": "text", "t": 5.5, "text": "x"},
        {"kind": "tap", "t": 6.0, "x": 10, "y": 10, "duration": 0.05},
        {"kind": "textEnd", "t": 6.01},
        {"kind": "longPress", "t": 7.0, "x": 10, "y": 10, "duration": 0.9},
        {"kind": "tap", "t": 7.5, "x": 20, "y": 20, "duration": 0, "cancelled": True},
        {"kind": "phase", "t": 8.0, "phase": "inactive"},
        {"kind": "phase", "t": 8.1, "phase": "background"},
        {"kind": "phase", "t": 9.0, "phase": "active"},
        '{"kind": "tap", "t": 9.5',  # cut off at the end of a growing recording
    ]


@pytest.fixture
def session(tmp_path):
    path = tmp_path / "s.jsonl.gz"
    text = "\n".join(line if isinstance(line, str) else json.dumps(line) for line in session_lines())
    path.write_bytes(gzip.compress(text.encode()))
    return path


def test_steps_merge_text_and_find_submits(session):
    events = prepare.build_events(prepare.sessionfile.read(session))
    assert [e["kind"] for e in events] == [
        "tap", "drag", "tap", "text", "submit", "tap", "text", "tap", "longPress", "longPress", "background", "foreground"]
    assert events[0]["screen"] == "home" and events[0]["gap"] == 1.0
    assert events[1]["screen"] == "home > album 1"
    assert events[3]["text"] == "daft"
    assert events[6]["text"] == "x"


def test_prepare_writes_steps_defaults_and_env(session, tmp_path):
    out = tmp_path / "out"
    result = subprocess.run([sys.executable, str(HERE / "prepare.py"), str(session), "--out", str(out), "--limit", "3"],
                            capture_output=True, text=True, check=True)
    assert "MUSA_USER_ID=42" in result.stdout
    assert "DEVICE_CANDIDATES=iPhone 13,iPhone 14,iPhone 16e" in result.stdout
    replay = json.loads((out / "events.json").read_text())
    assert replay["width"] == 390 and len(replay["events"]) == 3
    assert plistlib.loads((out / "defaults.plist").read_bytes()) == {"theme": "violet"}


@pytest.fixture
def server(session, tmp_path):
    log_path = tmp_path / "requests.jsonl"
    log = open(log_path, "w")
    srv = fake_tidal.make_server(session, port=0, log=log)
    port = srv.server_address[1]
    srv.RequestHandlerClass = fake_tidal.make_handler(fake_tidal.Recording(fake_tidal.sessionfile.read(session)), port, log)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{port}", log_path
    srv.shutdown()


def get(url, method="GET", headers=None):
    request = urllib.request.Request(url, method=method, headers=headers or {})
    try:
        with urllib.request.urlopen(request) as response:
            return response.status, response.read(), dict(response.headers)
    except urllib.error.HTTPError as error:
        return error.code, error.read(), dict(error.headers)


def test_fake_tidal_answers_from_the_recording(server):
    base, log = server
    # Same query in another order still matches exactly.
    assert get(f"{base}/openapi.tidal.com/v2/albums/1?countryCode=FI&include=items")[1] == b'{"data": {"id": "1"}}'
    # Repeated requests get the recorded answers in order, then the last again.
    url = f"{base}/openapi.tidal.com/v2/userCollections/42?page%5Bcursor%5D=a"
    assert [get(url)[1] for _ in range(3)] == [b'{"page": 1}', b'{"page": 2}', b'{"page": 2}']
    # Another query on a recorded path gets the nearest recorded answer.
    assert get(f"{base}/openapi.tidal.com/v2/albums/1?countryCode=SE")[0] == 200
    assert get(f"{base}/openapi.tidal.com/v2/artists/9")[0] == 404
    assert get(f"{base}/et.tidal.com/api/events", method="POST")[0] == 200
    assert get(f"{base}/openapi.tidal.com/v2/userCollections/42/relationships/tracks", method="POST")[0] == 204
    sessions = json.loads(get(f"{base}/api.tidal.com/v1/sessions")[1])
    assert sessions == {"userId": 42, "countryCode": "FI"}
    outcomes = [json.loads(line)["outcome"] for line in log.read_text().splitlines()]
    assert outcomes == ["exact", "exact", "exact", "exact", "near", "missing", "report", "write", "made"]


def test_fake_tidal_streams_silence(server):
    base, _ = server
    manifest = json.loads(get(f"{base}/openapi.tidal.com/v2/trackManifests/77?formats=FLAC")[1])
    uri = manifest["data"]["attributes"]["uri"]
    assert uri.endswith("/__musa/silence.wav")
    status, body, headers = get(base + "/__musa/silence.wav", headers={"Range": "bytes=0-1"})
    assert status == 206 and body == b"RI" and headers["Content-Range"].startswith("bytes 0-1/")


def test_scrub_removes_account_details_everywhere(tmp_path):
    import scrub
    me = {"kind": "http", "url": "https://openapi.tidal.com/v2/users/me",
          "body": json.dumps({"data": {"attributes": {"email": "real.person@mail.fi", "firstName": "Realname",
                                                       "username": "realuser42", "country": "FI"}}})}
    sub = {"kind": "http", "url": "https://api.tidal.com/v1/users/1/subscription",
           "body": json.dumps({"paymentType": "CARD", "validUntil": "2027-03-03", "status": "ACTIVE"})}
    owned = {"kind": "http", "url": "https://openapi.tidal.com/v2/playlists/1",
             "body": json.dumps({"owner": "Realname", "note": "by realuser42"})}
    manifest = {"kind": "http", "url": "https://openapi.tidal.com/v2/trackManifests/1", "body": '{"uri": "https://signed"}'}
    defaults = base64.b64encode(plistlib.dumps({"history": json.dumps(["realuser42"]).encode()},
                                               fmt=plistlib.FMT_BINARY)).decode()
    start = {"kind": "start", "defaults": defaults}
    binary = {"kind": "http", "url": "https://api.tidal.com/v1/blob",
              "bodyBase64": base64.b64encode(b"\xff\xfe" + "Realname".encode("utf-16-le")).decode()}
    source, target = tmp_path / "in.jsonl", tmp_path / "out.jsonl.gz"
    source.write_text("\n".join(json.dumps(e) for e in [start, me, sub, owned, manifest, binary]))
    subprocess.run([sys.executable, str(HERE / "scrub.py"), str(source), str(target)], check=True, capture_output=True)
    text = gzip.decompress(target.read_bytes()).decode()
    for real in ("real.person@mail.fi", "Realname", "realuser42", "CARD", "2027-03-03", "https://signed"):
        assert real not in text
    entries = [json.loads(line) for line in text.splitlines()]
    assert json.loads(entries[1]["body"])["data"]["attributes"]["country"] == "FI"
    assert json.loads(entries[2]["body"])["status"] == "ACTIVE"
    saved = plistlib.loads(base64.b64decode(entries[0]["defaults"]))
    assert json.loads(saved["history"]) == ["testuser"]
    assert entries[5]["bodyBase64"] == ""


def test_scrub_stops_on_utf16_account_text_in_defaults(tmp_path):
    me = {"kind": "http", "url": "https://openapi.tidal.com/v2/users/me",
          "body": json.dumps({"data": {"attributes": {"firstName": "Äijänpoika"}}})}
    # A key the scrubber doesn't edit, holding the name as UTF-16 plist text.
    defaults = base64.b64encode(plistlib.dumps({"Äijänpoika's mix": 1}, fmt=plistlib.FMT_BINARY)).decode()
    source, target = tmp_path / "in.jsonl", tmp_path / "out.jsonl.gz"
    source.write_text("\n".join(json.dumps(e) for e in [{"kind": "start", "defaults": defaults}, me]))
    result = subprocess.run([sys.executable, str(HERE / "scrub.py"), str(source), str(target)], capture_output=True)
    assert result.returncode != 0 and not target.exists()


def test_stats_come_from_the_recording_then_the_fallback(session, tmp_path):
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    class Stats(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            body = json.dumps({"from": "fallback", "path": self.path}).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        do_POST = do_GET

    fallback = ThreadingHTTPServer(("127.0.0.1", 0), Stats)
    threading.Thread(target=fallback.serve_forever, daemon=True).start()
    srv = fake_tidal.make_server(session, port=0, log=None,
                                 stats_fallback=f"http://127.0.0.1:{fallback.server_address[1]}")
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_address[1]}/__stats"
    try:
        assert get(f"{base}/api/stats/overview?period=30d")[1] == b'{"listens": 5}'
        other = json.loads(get(f"{base}/api/stats/hours?period=7d")[1])
        assert other == {"from": "fallback", "path": "/api/stats/hours?period=7d"}
        assert json.loads(get(f"{base}/api/plays", method="POST")[1])["from"] == "fallback"
        week = json.loads(get(f"{base}/api/stats/overview?period=7d")[1])
        assert week == {"from": "fallback", "path": "/api/stats/overview?period=7d"}
    finally:
        srv.shutdown()
        fallback.shutdown()


def test_scrub_finds_short_names_and_encoded_emails_and_keeps_clean_binary(tmp_path):
    import scrub
    me = {"kind": "http", "url": "https://openapi.tidal.com/v2/users/me",
          "body": json.dumps({"data": {"attributes": {"firstName": "Eva", "email": "eva.k@mail.fi"}}})}
    mix = {"kind": "http", "url": "https://openapi.tidal.com/v2/playlists/2?owner=eva.k%40mail.fi",
           "body": json.dumps({"description": "Mix for Eva", "other": "Evanescence"})}
    # Binary without text stays. Random binary can look like an address
    # here and there, and such a body is left out: the replay loses an
    # answer, while a missed address would reach GitHub.
    noise = base64.b64encode(bytes(range(128, 256)) * 1000).decode()
    blob = {"kind": "http", "url": "https://api.tidal.com/v1/blob", "bodyBase64": noise}
    source, target = tmp_path / "in.jsonl", tmp_path / "out.jsonl.gz"
    source.write_text("\n".join(json.dumps(e) for e in [{"kind": "start"}, me, mix, blob]))
    subprocess.run([sys.executable, str(HERE / "scrub.py"), str(source), str(target)], check=True, capture_output=True)
    entries = [json.loads(line) for line in gzip.decompress(target.read_bytes()).decode().splitlines()][1:]
    body = json.loads(entries[1]["body"])
    assert body == {"description": "Mix for Test", "other": "Evanescence"}
    assert "eva.k" not in entries[1]["url"]
    assert entries[2]["bodyBase64"] == noise
    # The check also sees a short name inside a JSON body.
    leftover = {"kind": "http", "url": "x", "body": json.dumps({"d": "Mix for Eva"})}
    assert scrub.found_in(scrub.texts_of(leftover), {"Eva": "Test"}) == {"Eva"}


def run_scrub(tmp_path, entries, *extra):
    source, target = tmp_path / "in.jsonl", tmp_path / "out.jsonl.gz"
    source.write_text("\n".join(json.dumps(e) for e in entries))
    result = subprocess.run([sys.executable, str(HERE / "scrub.py"), str(source), str(target), *extra], capture_output=True)
    text = gzip.decompress(target.read_bytes()).decode() if target.exists() else None
    return result, text


ME = {"kind": "http", "url": "https://openapi.tidal.com/v2/users/me",
      "body": json.dumps({"data": {"attributes": {"firstName": "Tobiaksen"}}})}


def test_scrub_finds_names_in_any_case(tmp_path):
    mix = {"kind": "http", "url": "https://openapi.tidal.com/v2/playlists/1",
           "body": json.dumps({"a": "tobiaksen bangers", "b": "TOBIAKSEN mix"})}
    result, text = run_scrub(tmp_path, [{"kind": "start"}, ME, mix])
    assert result.returncode == 0, result.stderr
    assert "obiaksen" not in text.lower()


def test_scrub_removes_signed_links_and_the_session_answer(tmp_path):
    video = {"kind": "http", "url": "https://openapi.tidal.com/v2/videoManifests/9",
             "body": json.dumps({"href": "https://v.tidal.com/x.m3u8?Policy=a&Signature=b&Key-Pair-Id=c"})}
    cover = {"kind": "http", "url": "https://openapi.tidal.com/v2/playlists/3",
             "body": json.dumps({"img": "https://s3.amazonaws.com/c.jpg?X-Amz-Security-Token=t&X-Amz-Signature=s"})}
    sessions = {"kind": "http", "url": "https://api.tidal.com/v1/sessions", "body": json.dumps({"sessionId": "secret-id"})}
    result, text = run_scrub(tmp_path, [{"kind": "start"}, ME, video, cover, sessions])
    assert result.returncode == 0, result.stderr
    for gone in ("Signature", "X-Amz", "secret-id", "Policy="):
        assert gone not in text
    assert "https://s3.amazonaws.com/c.jpg" in text


def test_scrub_fails_without_names_or_a_start(tmp_path):
    result, _ = run_scrub(tmp_path, [{"kind": "start"}, {"kind": "text", "text": "hello"}])
    assert result.returncode != 0
    result, _ = run_scrub(tmp_path, [ME, {"kind": "text", "text": "hello"}])
    assert result.returncode != 0
    names = tmp_path / "names"
    names.write_text("Tobiaksen\n")
    result, text = run_scrub(tmp_path, [{"kind": "start"}, {"kind": "text", "text": "tobiaksen"}], "--names", str(names))
    assert result.returncode == 0, result.stderr
    assert "obiaksen" not in text.lower()
