"""musa-stats: stores Musa's plays, serves the stats API and the stats page.

Clients keep their own queue and POST batches whenever the server is
reachable. Every play has a client-generated id, so a resent batch is
harmless. The API format is in API.md.

Env:
  MUSA_DB     SQLite path (default: ./musa-stats.db)
  MUSA_TOKEN  API token for every POST: plays, tracks, sessions and reset. If
              unset, read from ./token.txt, which the server creates with mode
              0600 on first run.
  MUSA_PORT   default 5007
  MUSA_ALLOW  comma-separated networks that may read stats, default
              192.168.1.0/24,100.64.0.0/10,127.0.0.0/8,::1/128
  MUSA_SESSIONS  folder for recorded app sessions (default: ./debug-sessions)
  MUSA_HOSTS  comma-separated host names the stats may be read under, besides
              IP addresses, localhost and *.ts.net (default: macbook,macbook.local)
"""
import gzip
import ipaddress
import json
import os
import re
import secrets
import tempfile
import zlib
from datetime import datetime
from pathlib import Path

from flask import Flask, abort, g, jsonify, render_template, request
from werkzeug.exceptions import HTTPException

import db
import stats
from answers import Answers

HERE = Path(__file__).resolve().parent
DEFAULT_ALLOW = "192.168.1.0/24,100.64.0.0/10,127.0.0.0/8,::1/128"
SESSION_ID = re.compile(r"[A-Za-z0-9_-]{1,64}")
MAX_SESSION_BYTES = 200 * 1024 * 1024


def load_token():
    token = os.environ.get("MUSA_TOKEN")
    if token:
        return token
    path = HERE / "token.txt"
    if not path.exists():
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(secrets.token_urlsafe(32) + "\n")
        print(f"Created API token in {path}")
    token = path.read_text().strip()
    if not token:
        raise RuntimeError(f"{path} is empty. Delete it to get a new token.")
    return token


def parse_networks(spec):
    return [ipaddress.ip_network(n.strip()) for n in spec.split(",") if n.strip()]


def address_allowed(addr, networks):
    try:
        ip = ipaddress.ip_address(addr or "")
    except ValueError:
        return False
    if ip.version == 6 and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    return any(ip.version == n.version and ip in n for n in networks)


def host_allowed(host, names):
    """Whether a read may be answered under this Host header. A web page can
    point its own domain at this server (DNS rebinding) and read the stats as
    its own, so only IP addresses and known names are answered."""
    host = (host or "").lower()
    if host.startswith("["):
        host = host[1:].split("]", 1)[0]
    elif host.count(":") == 1:
        host = host.split(":", 1)[0]
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        pass
    return host in names or host == "localhost" or host.endswith(".ts.net")


# The largest JSON body: thousands of plays fit in a few megabytes.
MAX_JSON_BYTES = 20 * 1024 * 1024
# All recorded sessions together, so uploads can't fill the disk.
MAX_SESSIONS_TOTAL = 2 * 1024 * 1024 * 1024


def view_scripts():
    """Every view type in static/views/, so a new file there is loaded by the pages."""
    return sorted(p.name for p in (HERE / "static" / "views").glob("*.js"))


def create_app(db_path=None, token=None, today=None, allow=None, sessions_dir=None):
    """Build the app. Tests pass their own database, token, date and networks."""
    app = Flask(__name__)
    app.json.sort_keys = False
    app.json.ensure_ascii = False
    db_path = str(db_path or os.environ.get("MUSA_DB") or HERE / "musa-stats.db")
    token = token or load_token()
    networks = parse_networks(allow or os.environ.get("MUSA_ALLOW") or DEFAULT_ALLOW)
    host_names = {h.strip().lower() for h in (os.environ.get("MUSA_HOSTS") or "macbook,macbook.local").split(",") if h.strip()}
    today = today or db.local_today
    sessions_dir = Path(sessions_dir or os.environ.get("MUSA_SESSIONS") or HERE / "debug-sessions")
    db.init_db(db_path)
    answers = Answers(db_path)

    def conn():
        if "db" not in g:
            g.db = db.connect(db_path)
        return g.db

    @app.teardown_appcontext
    def close_db(_exc):
        c = g.pop("db", None)
        if c is not None:
            c.close()

    @app.before_request
    def check_access():
        if request.endpoint == "health":
            return
        if request.method == "POST" and request.endpoint in ("submit_plays", "submit_tracks", "reset_stats", "submit_session"):
            auth = request.headers.get("Authorization", "")
            if not secrets.compare_digest(auth.encode(), f"Bearer {token}".encode()):
                abort(401, description="missing or invalid token")
            if request.endpoint in ("submit_plays", "submit_tracks", "submit_session"):
                return
        if not address_allowed(request.remote_addr, networks):
            abort(403, description="only the home network and the tailnet can read stats")
        if not host_allowed(request.host, host_names):
            abort(403, description="unknown host name; add it to MUSA_HOSTS")

    @app.errorhandler(HTTPException)
    def http_error(error):
        return jsonify(error=error.description), error.code

    @app.route("/health")
    def health():
        return jsonify(ok=True)

    def json_body():
        if (request.content_length or 0) > MAX_JSON_BYTES:
            abort(413, description="the body is larger than 20 MB")
        # A chunked body has no length, so the read itself stops at the limit.
        data = request.stream.read(MAX_JSON_BYTES + 1)
        if len(data) > MAX_JSON_BYTES:
            abort(413, description="the body is larger than 20 MB")
        try:
            return json.loads(data)
        except (ValueError, RecursionError):
            return None

    @app.route("/api/plays", methods=["POST"])
    def submit_plays():
        body = json_body()
        plays = body.get("plays") if isinstance(body, dict) else None
        try:
            stored = db.ingest(conn(), plays)
        except ValueError as e:
            abort(400, description=str(e))
        # The client deletes exactly these ids from its queue.
        return jsonify(stored=stored)

    @app.route("/api/tracks", methods=["POST"])
    def submit_tracks():
        """Track details that the client looked up on Tidal after the plays:
        genres, moods, bpm, key, popularity and the album's release date."""
        body = json_body()
        tracks = body.get("tracks") if isinstance(body, dict) else None
        try:
            stored = db.store_details(conn(), tracks)
        except ValueError as e:
            abort(400, description=str(e))
        return jsonify(stored=stored)

    @app.route("/api/tracks/missing-details")
    def missing_details():
        """Played tracks whose details the client hasn't sent yet."""
        try:
            limit = min(max(int(request.args.get("limit", 100)), 1), 1000)
        except ValueError:
            abort(400, description="limit must be an integer")
        return jsonify(ids=db.tracks_without_details(conn(), limit))

    @app.route("/api/tracks/details-status")
    def details_status():
        """How many played tracks have looked-up details, by status: complete,
        no_genres (Tidal has no genre for the track or its album), not_found
        (Tidal didn't return the track) and missing (not looked up yet)."""
        return jsonify(db.details_counts(conn()))

    @app.route("/api/debug/sessions/<session_id>", methods=["POST"])
    def submit_session(session_id):
        """A session recorded with Musa's developer options: Tidal's answers,
        taps, swipes and screens, one JSON object per line. The body may be
        compressed with raw deflate (X-Musa-Compression: deflate). Sending the
        same id again replaces the file, so the app can send a session as it grows."""
        if not SESSION_ID.fullmatch(session_id):
            abort(400, description="the session id may only have letters, digits, - and _")
        too_large = "the session is larger than 200 MB"
        if (request.content_length or 0) > MAX_SESSION_BYTES:
            abort(413, description=too_large)
        # A chunked body has no length, so the read itself stops at the limit.
        body = request.stream.read(MAX_SESSION_BYTES + 1)
        if len(body) > MAX_SESSION_BYTES:
            abort(413, description=too_large)
        if request.headers.get("X-Musa-Compression") == "deflate":
            # The limit holds for the unpacked session too, so a small body
            # can't unpack to gigabytes.
            inflater = zlib.decompressobj(-15)
            try:
                body = inflater.decompress(body, MAX_SESSION_BYTES + 1)
            except zlib.error:
                abort(400, description="the body isn't raw deflate data")
            if len(body) > MAX_SESSION_BYTES or inflater.unconsumed_tail:
                abort(413, description=too_large)
            if not inflater.eof:
                abort(400, description="the body isn't raw deflate data")
        sessions_dir.mkdir(parents=True, exist_ok=True)
        path = sessions_dir / f"{session_id}.jsonl.gz"
        others = sum(p.stat().st_size for p in sessions_dir.glob("*.jsonl.gz") if p != path)
        if others + len(body) // 4 > MAX_SESSIONS_TOTAL:
            return jsonify(error="the stored sessions take 2 GB; delete some on the server"), 507
        # A file of its own for each upload, so two uploads of one id at
        # once can't mix: the last to finish wins.
        with tempfile.NamedTemporaryFile(dir=sessions_dir, prefix=f".{session_id}-", suffix=".part", delete=False) as raw:
            partial = Path(raw.name)
            try:
                with gzip.GzipFile(fileobj=raw, mode="wb") as out:
                    out.write(body)
            except BaseException:
                partial.unlink(missing_ok=True)
                raise
        os.replace(partial, path)
        lines = body.count(b"\n") + (1 if body and not body.endswith(b"\n") else 0)
        return jsonify(stored=session_id, bytes=len(body), lines=lines)

    @app.route("/api/reset", methods=["POST"])
    def reset_stats():
        """Deletes every play and its track metadata. Needs the token and a home
        or tailnet address. A copy of the database is saved in backups/ first."""
        # The write lock is held from before the copy until the rows are gone,
        # so a play that arrives meanwhile is stored after the reset. SQLite
        # can't copy from the connection that holds the lock, so a second one does.
        conn().execute("BEGIN IMMEDIATE")
        source = db.connect(db_path)
        try:
            backup = db.backup(source, Path(db_path).parent / "backups")
        finally:
            source.close()
        deleted = db.reset(conn())
        return jsonify(deleted=deleted, backup=backup.name)

    @app.route("/api/plays", methods=["GET"])
    def recent_plays():
        try:
            limit = min(max(int(request.args.get("limit", 50)), 1), 500)
            before = float(request.args["before"]) if request.args.get("before") else None
        except ValueError:
            abort(400, description="limit must be an integer and before a number of Unix seconds")
        # Plays that started at the same moment are ordered by id, so the
        # next page starts after the last id too and skips none of them.
        after_id = request.args.get("after_id")
        if before is None:
            where, params = "", []
        elif after_id:
            where, params = "WHERE p.started_at < ? OR (p.started_at = ? AND p.id > ?)", [before, before, after_id]
        else:
            where, params = "WHERE p.started_at < ?", [before]
        rows = conn().execute(
            f"""SELECT p.id, p.started_at, p.ended_at, p.local_date, p.ms_played, p.duration_ms,
                       p.end_reason, p.is_listen, p.is_skip, p.track_id,
                       COALESCE(t.title, p.track_id) AS title, t.version, t.artist_names,
                       t.album_id, al.title AS album_title, al.image,
                       p.source, p.device, p.quality, p.output_route, p.network, p.context
                FROM all_plays p
                LEFT JOIN tracks t ON t.id = p.track_id
                LEFT JOIN albums al ON al.id = t.album_id
                {where}
                ORDER BY p.started_at DESC, p.id LIMIT ?""",
            [*params, limit],
        ).fetchall()
        items = []
        for r in rows:
            item = dict(r)
            item["local_time"] = datetime.fromtimestamp(item["started_at"], db.TZ).strftime("%H:%M")
            item["is_listen"], item["is_skip"] = bool(item["is_listen"]), bool(item["is_skip"])
            for key in ("artist_names", "context"):
                if item[key]:
                    item[key] = json.loads(item[key])
            items.append(item)
        more = len(items) == limit
        return jsonify(tz=db.TZ_NAME, items=items,
                       next_before=items[-1]["started_at"] if more else None,
                       next_after_id=items[-1]["id"] if more else None)

    @app.route("/api/stats")
    def catalog():
        return jsonify(
            tz=db.TZ_NAME,
            shared_params={
                "period": {"type": "string", "choices": stats.core.PERIOD_NAMES,
                           "default": "30d, or all for the detail endpoints"},
                "from": {"type": "date", "description": "YYYY-MM-DD, instead of period"},
                "to": {"type": "date", "description": "YYYY-MM-DD, instead of period"},
                "count": {"type": "string", "choices": stats.core.COUNT_MODES, "default": "listens"},
            },
            endpoints=[st.catalog() for st in stats.REGISTRY.values()],
        )

    def add_stat_routes(st):
        def api(**path_values):
            day = today()
            version = answers.current_version()
            key = (request.path, request.query_string, day)
            found = answers.get(key, version)
            if found is None:
                try:
                    body = stats.run(st, conn(), request.args, path_values, day)
                except stats.ParamError as e:
                    abort(400, description=str(e))
                found = answers.keep(key, version, jsonify(body).get_data())
            body, packed = found
            use_gzip = packed is not None and "gzip" in request.accept_encodings
            response = app.response_class(packed if use_gzip else body, mimetype="application/json")
            if packed is not None:
                response.headers["Vary"] = "Accept-Encoding"
            if use_gzip:
                response.headers["Content-Encoding"] = "gzip"
            return response

        def page(**path_values):
            return render_template("view.html", stat=st.catalog(), scripts=view_scripts())

        app.add_url_rule(f"/api/stats/{st.name}", f"stat:{st.name}", api)
        app.add_url_rule(f"/views/{st.name}", f"view:{st.name}", page)

    for st in stats.REGISTRY.values():
        add_stat_routes(st)

    @app.route("/")
    def index():
        return render_template("index.html", scripts=view_scripts())

    return app


if __name__ == "__main__":
    port = int(os.environ.get("MUSA_PORT", 5007))
    create_app().run(host="0.0.0.0", port=port, threaded=True)
