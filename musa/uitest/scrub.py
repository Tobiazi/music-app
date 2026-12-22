"""Removes what a replay doesn't need and GitHub shouldn't get from a session:
the account's email address, names, username and subscription details,
Tidal's signed stream and video URLs, signed cover URLs and the session id.

The real values are read from the session's users/me answer, and from a file
of names, one per line, given with --names. They are replaced wherever they
occur, in any case, such as a playlist's owner name or Musa's settings. The
scrub fails if any of them is still in the output, and when it has no names
to look for at all.

Search text, library and listening data stay: the replay needs them. That is
why replay.sh encrypts the scrubbed session before it leaves the PC.

Usage: python3 scrub.py IN.jsonl.gz OUT.jsonl.gz [--names FILE]
"""
import base64
import gzip
import json
import plistlib
import re
import sys
from urllib.parse import quote, unquote_plus
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sessionfile  # noqa: E402

EMAIL = re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+")
# For bytes read as text: random binary read as UTF-16 gives letters of every
# script, which the pattern above takes for email addresses.
ASCII_EMAIL = re.compile(r"[A-Za-z0-9.+_-]+@[A-Za-z0-9-]+\.[A-Za-z0-9.-]+")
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


def pattern(original):
    """How a real value is found inside longer text, in any case. Emails and
    values of 5 or more letters anywhere; names of 3 or 4 letters as whole
    words, so "Eva" is found in "Mix for Eva" but not in "Evanescence";
    shorter ones only as a whole string."""
    if "@" in original or len(original) >= 5:
        return re.compile(re.escape(original), re.IGNORECASE)
    if len(original) >= 3:
        return re.compile(r"(?<!\w)" + re.escape(original) + r"(?!\w)", re.IGNORECASE)
    return None


# A query string that signs a URL: Tidal's video and cover links, S3 links.
SIGNED_QUERY = re.compile(r"(https?://[^\s\"'?]+)\?[^\s\"']*(?i:signature|x-amz-|token=|policy=|key-pair-id=|hdnt[sl]?=|\bsig=)[^\s\"']*")
# Answers a replay doesn't need that hold signed links or Tidal's session id.
BLANKED = ("/trackManifests/", "/videoManifests/", "/v1/sessions")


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
        lowered = {k.lower(): v for k, v in real.items()}
        if value.lower() in lowered:
            return lowered[value.lower()]
        value = SIGNED_QUERY.sub(lambda m: m.group(1), value)
        # Longest first, so a name inside an email doesn't break the email up.
        for original, stand_in in sorted(real.items(), key=lambda item: -len(item[0])):
            # In URLs and form bodies, such as real%40mail.fi.
            encoded = quote(original, safe="")
            if encoded != original:
                value = value.replace(encoded, quote(stand_in, safe=""))
            found = pattern(original)
            if found:
                value = found.sub(lambda _: stand_in, value)
        return EMAIL.sub("user@example.com", value)
    return value


def scrub(entry, real=None):
    real = real or {}
    if entry.get("kind") == "http" and "body" in entry:
        if any(part in entry.get("url", "") for part in BLANKED):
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
            texts = decodings(base64.b64decode(entry[key]))
            if found_in(texts, real) or emails_in(texts, ASCII_EMAIL):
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


def texts_of(entry):
    """Every piece of text in a scrubbed entry: its strings, the strings in
    JSON bodies, and its base64 data read as text."""
    texts = []

    def walk(value):
        if isinstance(value, dict):
            for key, inner in value.items():
                texts.append(str(key))
                walk(inner)
        elif isinstance(value, list):
            for inner in value:
                walk(inner)
        elif isinstance(value, bytes):
            texts.extend(decodings(value))
            try:
                walk(json.loads(value))
            except (json.JSONDecodeError, UnicodeDecodeError):
                pass
        elif isinstance(value, str):
            texts.append(value)
            texts.append(unquote_plus(value))
            texts.append(unquote_plus(unquote_plus(value)))
            if value[:1] in "{[":
                try:
                    walk(json.loads(value))
                except json.JSONDecodeError:
                    pass

    for key, value in entry.items():
        if key == "defaults" and value:
            data = base64.b64decode(value)
            texts.extend(decodings(data))
            walk(plistlib.loads(data))
        elif key in ("bodyBase64", "requestBodyBase64") and value:
            texts.extend(decodings(base64.b64decode(value)))
        else:
            walk(value)
    return texts


def found_in(texts, real):
    """The real values in the texts."""
    left = set()
    for original in real:
        found = pattern(original)
        for text in texts:
            if text.lower() == original.lower() or (found and found.search(text)):
                left.add(original)
                break
    return left


def emails_in(texts, email=EMAIL):
    return {m for text in texts for m in email.findall(text) if m != "user@example.com"}


def names_from(path):
    """Names from a file, one per line, to replace with the stand-in name."""
    if not path:
        return {}
    lines = Path(path).expanduser().read_text().splitlines()
    return {line.strip(): "Test" for line in lines if len(line.strip()) >= 2}


def final_texts(entries):
    """The entries with only the last of each run of text changes, the one
    prepare.py replays. The ones before it hold a typed name letter by
    letter, which no check here finds."""
    kept, replaced = [], False
    for entry in reversed(entries):
        kind = entry.get("kind")
        if kind == "text":
            if replaced:
                continue
            replaced = True
        elif kind in ("tap", "longPress", "drag", "textEnd", "launch") or entry.get("phase") == "background":
            replaced = False
        kept.append(entry)
    return kept[::-1]


def main():
    args = sys.argv[1:]
    names = None
    if "--names" in args:
        at = args.index("--names")
        names = args[at + 1]
        del args[at:at + 2]
    entries = sessionfile.read(args[0])
    if not any(e.get("kind") == "start" for e in entries):
        sys.exit("Scrub failed: this is no recorded session, as it has no start entry. An app log?")
    real = names_from(names) | account_values(entries)
    if not real:
        sys.exit("Scrub failed: the session has no users/me answer, so its names are unknown. "
                 "Give them with --names FILE.")
    scrubbed = [scrub(e, real) for e in final_texts(entries)]
    leftover = [e for e in scrubbed if SIGNED_QUERY.search(json.dumps(e, ensure_ascii=False))]
    if leftover:
        sys.exit(f"Scrub failed: {len(leftover)} entries still hold signed URLs.")
    left, emails = set(), set()
    for e in scrubbed:
        texts = texts_of(e)
        left |= found_in(texts, real)
        # Decoded bytes only count ASCII addresses; see ASCII_EMAIL.
        emails |= emails_in(texts, ASCII_EMAIL)
    text = "\n".join(json.dumps(e, ensure_ascii=False) for e in scrubbed) + "\n"
    emails |= emails_in([text])
    if left or emails:
        sys.exit(f"Scrub failed: {len(left)} account values and {len(emails)} email addresses are still in the session.")
    Path(args[1]).write_bytes(gzip.compress(text.encode()))
    print(f"Scrubbed {len(entries)} entries, replaced {len(real)} account values", file=sys.stderr)


if __name__ == "__main__":
    main()
