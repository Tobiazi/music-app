"""A stand-in for Tidal's API that answers with the answers of a recorded session.

Musa in test mode sends every request for a tidal.com API host here, with the
host as the first part of the path: http://127.0.0.1:8765/openapi.tidal.com/v2/...

- A request recorded with the same method, path and query gets the recorded
  answers in the order they were recorded, then the last one again.
- Otherwise a recorded request for the same path with the most query values
  in common answers ("near").
- Stream manifests point at a silent WAV file served here, since Tidal's signed
  stream URLs expire after an hour.
- Play reports (et.tidal.com, ec.tidal.com) and writes that weren't recorded
  get an empty success. Other unknown requests get 404.
- Musa's musa-stats address points at /__stats here. Recorded musa-stats
  answers are served like Tidal's. Anything else under /__stats goes to
  --stats-fallback, a real musa-stats with sample data, if given.

Every request and how it was answered goes into --log as JSON lines.

Usage: python3 fake_tidal.py SESSION [--port 8765] [--log requests.jsonl]
                             [--stats-fallback http://127.0.0.1:5007]
"""
import argparse
import base64
import io
import json
import re
import sys
import threading
import urllib.error
import urllib.request
import wave
from collections import defaultdict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qsl, urlsplit

sys.path.insert(0, __import__("os").path.dirname(__file__))
import sessionfile  # noqa: E402

SILENCE_SECONDS = 600
STATS = "__stats"
REPORT_HOSTS = {"et.tidal.com", "ec.tidal.com"}
MANIFEST = re.compile(r"^/v2/trackManifests/([^/]+)$")


def split(url):
    """('openapi.tidal.com', '/v2/tracks', (('a', '1'),)) style key parts. Any
    host that isn't Tidal's is musa-stats, whatever its address was."""
    parts = urlsplit(url)
    host = parts.netloc if parts.hostname and parts.hostname.endswith("tidal.com") else STATS
    return host, parts.path, tuple(sorted(parse_qsl(parts.query, keep_blank_values=True)))


def same_thing(recorded, wanted):
    """Whether a recorded query asked for the same page, search or ids. Another
    page isn't a near answer: its cursor would lead back to pages already read."""
    names = {name for name, _ in recorded | wanted if name == "page[cursor]" or name.startswith("filter[")}
    return names <= {name for name, _ in recorded & wanted}


class Recording:
    def __init__(self, entries):
        self.header = next((e for e in entries if e.get("kind") == "start"), {})
        self.exact = defaultdict(list)
        self.by_path = defaultdict(list)
        self.served = defaultdict(int)
        self.lock = threading.Lock()
        for entry in entries:
            # Musa answers a 401 by refreshing its login, which can't work here.
            if entry.get("kind") != "http" or entry.get("status", 401) == 401:
                continue
            host, path, query = split(entry["url"])
            method = entry.get("method", "GET")
            self.exact[(method, host, path, query)].append(entry)
            self.by_path[(method, host, path)].append((set(query), entry))

    def find(self, method, host, path, query):
        key = (method, host, path, query)
        with self.lock:
            answers = self.exact.get(key)
            if answers:
                index = min(self.served[key], len(answers) - 1)
                self.served[key] += 1
                return answers[index], "exact"
        wanted = set(query)
        near = [item for item in self.by_path.get((method, host, path), []) if same_thing(item[0], wanted)]
        if near:
            _, entry = max(near, key=lambda item: len(item[0] & wanted))
            return entry, "near"
        return None, "missing"


def silence_wav():
    out = io.BytesIO()
    with wave.open(out, "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(2)
        file.setframerate(8000)
        file.writeframes(b"\0\0" * 8000 * SILENCE_SECONDS)
    return out.getvalue()


def make_handler(recording, port, log, stats_fallback=None):
    silence = silence_wav()
    log_lock = threading.Lock()

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *args):
            pass

        def note(self, outcome, status, recorded=None):
            if log is None:
                return
            line = {"method": self.command, "path": self.path, "outcome": outcome, "status": status}
            if recorded:
                line["recorded"] = recorded
            with log_lock:
                log.write(json.dumps(line) + "\n")
                log.flush()

        def send(self, status, body=b"", content_type="application/vnd.api+json", headers=None):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            for name, value in (headers or {}).items():
                self.send_header(name, value)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def send_json(self, status, value):
            self.send(status, json.dumps(value).encode())

        def handle_any(self):
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else b""
            parts = urlsplit(self.path)
            if parts.path == "/__musa/health":
                return self.send_json(200, {"ok": True})
            if parts.path == "/__musa/silence.wav":
                return self.serve_silence()
            segments = parts.path.lstrip("/").split("/", 1)
            host = segments[0]
            path = "/" + (segments[1] if len(segments) > 1 else "")
            query = tuple(sorted(parse_qsl(parts.query, keep_blank_values=True)))

            if host in REPORT_HOSTS:
                self.note("report", 200)
                return self.send_json(200, {})
            manifest = MANIFEST.match(path) if host == "openapi.tidal.com" else None
            if manifest:
                self.note("manifest", 200)
                return self.send_json(200, {"data": {
                    "id": manifest.group(1),
                    "type": "trackManifests",
                    "attributes": {
                        "uri": f"http://127.0.0.1:{port}/__musa/silence.wav",
                        "formats": ["FLAC"],
                        "trackPresentation": "FULL",
                        "previewReason": None,
                        "drmData": None,
                    },
                }})

            entry, outcome = recording.find(self.command, host, path, query)
            # Stats for another period or day are another answer, not a near one.
            if host == STATS and (entry is None or outcome != "exact" or self.command != "GET"):
                return self.forward_stats(path, parts.query, body)
            if entry is None and host == "api.tidal.com" and path == "/v1/sessions":
                self.note("made", 200)
                return self.send_json(200, {
                    "userId": recording.header.get("userId", 0),
                    "countryCode": recording.header.get("countryCode", "FI"),
                })
            if entry is None:
                if self.command in ("POST", "PATCH", "DELETE", "PUT"):
                    self.note("write", 204)
                    return self.send(204)
                self.note("missing", 404)
                return self.send_json(404, {"errors": [{"status": "404", "detail": "Not in the recorded session."}]})
            if "bodyBase64" in entry:
                body = base64.b64decode(entry["bodyBase64"])
            else:
                body = entry.get("body", "").encode()
            status = entry.get("status", 200)
            self.note(outcome, status, entry["url"] if outcome == "near" else None)
            if status == 204:
                body = b""
            self.send(status, body, entry.get("contentType") or "application/vnd.api+json")

        def forward_stats(self, path, query, body):
            if not stats_fallback:
                self.note("missing", 404)
                return self.send_json(404, {"error": "not in the recorded session"})
            url = stats_fallback.rstrip("/") + path + (f"?{query}" if query else "")
            headers = {k: v for k, v in self.headers.items() if k.lower() in ("authorization", "content-type")}
            request = urllib.request.Request(url, data=body or None, method=self.command, headers=headers)
            try:
                with urllib.request.urlopen(request, timeout=30) as response:
                    status, data, kind = response.status, response.read(), response.headers.get("Content-Type", "application/json")
            except urllib.error.HTTPError as error:
                status, data, kind = error.code, error.read(), error.headers.get("Content-Type", "application/json")
            except OSError:
                status, data, kind = 502, b'{"error": "the stats fallback is unreachable"}', "application/json"
            self.note("stats-fallback", status)
            self.send(status, data, kind)

        def serve_silence(self):
            size = len(silence)
            match = re.match(r"bytes=(\d*)-(\d*)", self.headers.get("Range", ""))
            if not match:
                return self.send(200, silence, "audio/wav", {"Accept-Ranges": "bytes"})
            if not match.group(1) and match.group(2):
                # bytes=-N: the last N bytes.
                start, end = max(size - int(match.group(2)), 0), size - 1
            else:
                start = int(match.group(1) or 0)
                end = int(match.group(2)) if match.group(2) else size - 1
            end = min(end, size - 1)
            if start > end:
                return self.send(416, b"", "audio/wav", {"Content-Range": f"bytes */{size}"})
            self.send(206, silence[start:end + 1], "audio/wav", {
                "Accept-Ranges": "bytes",
                "Content-Range": f"bytes {start}-{end}/{size}",
            })

        do_GET = do_POST = do_PATCH = do_DELETE = do_PUT = do_HEAD = handle_any

    return Handler


def make_server(session_path, port=8765, log=None, stats_fallback=None):
    recording = Recording(sessionfile.read(session_path))
    return ThreadingHTTPServer(("127.0.0.1", port), make_handler(recording, port, log, stats_fallback))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("session")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--log")
    parser.add_argument("--stats-fallback")
    args = parser.parse_args()
    log = open(args.log, "a") if args.log else None
    server = make_server(args.session, args.port, log, args.stats_fallback)
    print(f"Fake Tidal on http://127.0.0.1:{args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
