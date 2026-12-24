"""Keeps the stats answers until the database or the date changes.

Every answer of /api/stats/<name> follows from the database, the request's
path and query, and today's date. So one that was worked out is good until one
of them changes.
"""
import gzip
import os
import sqlite3
import threading
from collections import OrderedDict

MAX_BYTES = 16 * 1024 * 1024
# A smaller answer fits in one packet anyway.
GZIP_FROM = 1200


class Answers:
    def __init__(self, db_path):
        self.db_path = db_path
        self.lock = threading.Lock()
        self.conn = None
        self.file = None
        self.opened = 0
        self.kept = OrderedDict()  # key: (body, gzip body or None)
        self.version = None
        self.size = 0

    def current_version(self):
        """Changes whenever the database does. Call it before the answer is
        worked out: a play that is stored meanwhile then only makes the answer
        be worked out once more, and never leaves an old one under a new version."""
        with self.lock:
            stat = os.stat(self.db_path)
            # Another file, such as a backup put back, needs a new connection.
            if self.conn is None or self.file != (stat.st_dev, stat.st_ino):
                if self.conn is not None:
                    self.conn.close()
                self.conn = sqlite3.connect(self.db_path, check_same_thread=False, isolation_level=None)
                self.file = (stat.st_dev, stat.st_ino)
                self.opened += 1
            # data_version goes up when any other connection commits. This one
            # never writes. The size and time are for a backup copied over the file.
            changes = self.conn.execute("PRAGMA data_version").fetchone()[0]
            version = (self.opened, changes, stat.st_size, stat.st_mtime_ns)
            if version != self.version:
                self.kept.clear()
                self.size = 0
                self.version = version
            return version

    def get(self, key, version):
        with self.lock:
            if version != self.version or key not in self.kept:
                return None
            self.kept.move_to_end(key)
            return self.kept[key]

    def keep(self, key, version, body):
        packed = gzip.compress(body, 6) if len(body) >= GZIP_FROM else None
        size = len(body) + len(packed or b"")
        with self.lock:
            if version == self.version and key not in self.kept:
                self.kept[key] = (body, packed)
                self.size += size
                while self.size > MAX_BYTES:
                    _, (old, old_packed) = self.kept.popitem(last=False)
                    self.size -= len(old) + len(old_packed or b"")
        return body, packed
