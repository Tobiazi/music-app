"""Reads a session recorded with Musa's developer options."""
import gzip
import json
from pathlib import Path


def read(path):
    """The entries of a session file, .jsonl or .jsonl.gz, in order. A line
    cut off at the end, from a recording sent while it grew, is skipped."""
    path = Path(path)
    raw = path.read_bytes()
    if raw[:2] == b"\x1f\x8b":
        raw = gzip.decompress(raw)
    entries = []
    for line in raw.splitlines():
        if not line.strip():
            continue
        try:
            entries.append(json.loads(line))
        except ValueError:  # Also a line cut off inside a letter.
            continue
    return entries
