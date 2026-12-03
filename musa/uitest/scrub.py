"""Removes what a replay doesn't need and GitHub shouldn't get from a session:
email addresses and Tidal's signed stream URLs.

Usage: python3 scrub.py IN.jsonl.gz OUT.jsonl.gz
"""
import gzip
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sessionfile  # noqa: E402

EMAIL = re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+")


def scrub_value(value):
    if isinstance(value, dict):
        return {k: ("user@example.com" if k == "email" and isinstance(v, str) else scrub_value(v)) for k, v in value.items()}
    if isinstance(value, list):
        return [scrub_value(v) for v in value]
    return value


def scrub(entry):
    if entry.get("kind") != "http" or "body" not in entry:
        return entry
    if "/trackManifests/" in entry.get("url", ""):
        entry["body"] = "{}"
        return entry
    try:
        entry["body"] = json.dumps(scrub_value(json.loads(entry["body"])), ensure_ascii=False)
    except json.JSONDecodeError:
        entry["body"] = EMAIL.sub("user@example.com", entry["body"])
    return entry


def main():
    entries = [scrub(e) for e in sessionfile.read(sys.argv[1])]
    text = "\n".join(json.dumps(e, ensure_ascii=False) for e in entries) + "\n"
    Path(sys.argv[2]).write_bytes(gzip.compress(text.encode()))
    print(f"Scrubbed {len(entries)} entries", file=sys.stderr)


if __name__ == "__main__":
    main()
