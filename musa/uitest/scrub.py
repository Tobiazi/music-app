"""Removes what a replay doesn't need and GitHub shouldn't get from a session:
the account's email address, names, username and subscription details, and
Tidal's signed stream URLs.

The real values are read from the session's users/me answer and replaced
wherever they occur, such as a playlist's owner name or Musa's settings. The
scrub fails if any of them is still in the output.

Usage: python3 scrub.py IN.jsonl.gz OUT.jsonl.gz
"""
import base64
import gzip
import json
import plistlib
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sessionfile  # noqa: E402

EMAIL = re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+")
STAND_INS = {
    "email": "user@example.com",
    "firstName": "Test",
    "lastName": "User",
    "username": "testuser",
    "nickname": "testuser",
}
SUBSCRIPTION = {
    "paymentType": "UNKNOWN",
    "startDate": "2025-01-01T00:00:00.000+0000",
    "validUntil": "2027-01-01T00:00:00.000+0000",
}


def account_values(entries):
    """The real email, names and username, as {value: stand-in}."""
    found = {}

    def walk(value):
        if isinstance(value, dict):
            for key, inner in value.items():
                # A session scrubbed before holds the stand-ins already.
                if (key in STAND_INS and isinstance(inner, str) and len(inner) >= 2
                        and inner not in STAND_INS.values()):
                    found[inner] = STAND_INS[key]
                walk(inner)
        elif isinstance(value, list):
            for inner in value:
                walk(inner)

    for entry in entries:
        if entry.get("kind") == "http" and "/users" in entry.get("url", ""):
            try:
                walk(json.loads(entry.get("body", "")))
            except json.JSONDecodeError:
                pass
    return found


def replace(value, real):
    if isinstance(value, dict):
        out = {}
        for key, inner in value.items():
            if key in STAND_INS and isinstance(inner, str):
                out[key] = STAND_INS[key]
            elif key in SUBSCRIPTION and isinstance(inner, str):
                out[key] = SUBSCRIPTION[key]
            else:
                out[key] = replace(inner, real)
        return out
    if isinstance(value, list):
        return [replace(inner, real) for inner in value]
    if isinstance(value, str):
        if value in real:
            return real[value]
        for original, stand_in in real.items():
            # Emails and usernames inside longer text, such as a description.
            if "@" in original or len(original) >= 5:
                value = value.replace(original, stand_in)
        return EMAIL.sub("user@example.com", value)
    return value


def scrub(entry, real=None):
    real = real or {}
    if entry.get("kind") == "http" and "body" in entry:
        if "/trackManifests/" in entry.get("url", ""):
            entry["body"] = "{}"
        else:
            try:
                entry["body"] = json.dumps(replace(json.loads(entry["body"]), real), ensure_ascii=False)
            except json.JSONDecodeError:
                entry["body"] = replace(entry["body"], real)
    if entry.get("kind") in ("start", "launch") and entry.get("defaults"):
        defaults = plistlib.loads(base64.b64decode(entry["defaults"]))
        entry["defaults"] = base64.b64encode(plistlib.dumps(scrub_plist(defaults, real), fmt=plistlib.FMT_BINARY)).decode()
    for key in ("url", "requestBody", "text", "label"):
        if isinstance(entry.get(key), str):
            entry[key] = replace(entry[key], real)
    for key in ("bodyBase64", "requestBodyBase64"):
        # Bodies that aren't UTF-8 text. They can't be edited safely, so a
        # body that holds an account value, or any email, is left out.
        if isinstance(entry.get(key), str):
            data = base64.b64decode(entry[key])
            if binary_leftovers(data, real) or any(EMAIL.search(t) for t in decodings(data)):
                entry[key] = ""
    return entry


def scrub_plist(value, real):
    if isinstance(value, dict):
        return {k: scrub_plist(v, real) for k, v in value.items()}
    if isinstance(value, list):
        return [scrub_plist(v, real) for v in value]
    if isinstance(value, bytes):
        # Musa keeps some settings as JSON in Data values.
        try:
            return json.dumps(replace(json.loads(value), real), ensure_ascii=False).encode()
        except (json.JSONDecodeError, UnicodeDecodeError):
            return value
    if isinstance(value, str):
        return replace(value, real)
    return value


def decodings(data):
    """The bytes read as UTF-8 and as UTF-16, which binary plists use for
    text that isn't ASCII."""
    texts = [data.decode("utf-8", errors="ignore")]
    for encoding in ("utf-16-be", "utf-16-le"):
        for start in (0, 1):
            chunk = data[start:]
            texts.append(chunk[: len(chunk) // 2 * 2].decode(encoding, errors="ignore"))
    return texts


def binary_leftovers(data, real):
    return sorted({value for text in decodings(data) for value in leftovers(text, real)})


def leftovers(text, real):
    """Real values still in the scrubbed text. Short names count only as whole JSON strings."""
    left = []
    for original in real:
        needle = original if ("@" in original or len(original) >= 5) else json.dumps(original)
        if needle in text:
            left.append(original)
    return left


def main():
    entries = sessionfile.read(sys.argv[1])
    real = account_values(entries)
    scrubbed = [scrub(e, real) for e in entries]
    text = "\n".join(json.dumps(e, ensure_ascii=False) for e in scrubbed) + "\n"
    left = leftovers(text, real)
    # The settings and binary bodies are base64 inside the text; check them
    # decoded too.
    for e in scrubbed:
        for key in ("defaults", "bodyBase64", "requestBodyBase64"):
            if e.get(key):
                data = base64.b64decode(e[key])
                left += binary_leftovers(data, real)
                if key != "defaults" and any(EMAIL.search(t) for t in decodings(data)):
                    left.append("email")
    if left or EMAIL.search(text.replace("user@example.com", "")):
        sys.exit(f"Scrub failed: {len(left)} account values or an email address are still in the session.")
    Path(sys.argv[2]).write_bytes(gzip.compress(text.encode()))
    print(f"Scrubbed {len(entries)} entries, replaced {len(real)} account values", file=sys.stderr)


if __name__ == "__main__":
    main()
