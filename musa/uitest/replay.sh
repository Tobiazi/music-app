#!/usr/bin/env bash
# Fetches a recorded session from musa-stats on the macbook, removes the
# account's names, email and signed URLs, encrypts it, uploads it to the
# ui-sessions release of this repo and starts the UI replay workflow. Run on
# the PC.
#
# The repo is public, and the scrubbed session still holds searches, the
# library and listening history, so only the encrypted file leaves the PC.
# The key is in ~/.config/musa/replay-key and in the MUSA_REPLAY_KEY secret,
# which this script sets the first time. The workflow encrypts its results
# with the same key and deletes the session when it's done. To read the
# results: musa/uitest/replay.sh --open replay.tar.gz.enc
#
# Usage: musa/uitest/replay.sh [SESSION_ID] [LIMIT]
#        Without an id it takes the newest session, not an app log.
#        Names that Tidal's users/me answer may not hold, one per line, go in
#        ~/.config/musa/replay-names.
set -euo pipefail

KEY_FILE=~/.config/musa/replay-key
NAMES_FILE=~/.config/musa/replay-names

if [[ "${1:-}" == "--open" ]]; then
  OUT=${3:-replay-results}
  mkdir -p "$OUT"
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass "file:$KEY_FILE" -in "$2" | tar -xz -C "$OUT"
  echo "Results in $OUT"
  exit 0
fi
cd "$(dirname "$0")"

if [[ ! -s "$KEY_FILE" ]]; then
  mkdir -p "$(dirname "$KEY_FILE")"
  # Moved into place last: a key file without the secret would never be sent.
  (umask 077 && openssl rand -base64 48 > "$KEY_FILE.new")
  gh secret set MUSA_REPLAY_KEY < "$KEY_FILE.new"
  mv "$KEY_FILE.new" "$KEY_FILE"
  echo "Made a new replay key and set the MUSA_REPLAY_KEY secret."
fi

# The scrub must still work before anything is uploaded.
uv run --quiet --with pytest --with flask pytest -q . >/dev/null

REMOTE=koodailu-redi/musa-stats/debug-sessions
# Only finished uploads: the server writes to a .part file first. App logs
# are saved in the same folder and aren't sessions.
ID=${1:-$(ssh macbook "cd $REMOTE && ls -t -- *.jsonl.gz | grep -v '^applog-' | head -1" | sed 's/\.jsonl\.gz$//')}
LIMIT=${2:-0}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

scp -q "macbook:$REMOTE/$ID.jsonl.gz" "$WORK/raw.jsonl.gz"
NAMES=()
[[ -s "$NAMES_FILE" ]] && NAMES=(--names "$NAMES_FILE")
python3 scrub.py "$WORK/raw.jsonl.gz" "$WORK/$ID.jsonl.gz" "${NAMES[@]}"
openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass "file:$KEY_FILE" \
  -in "$WORK/$ID.jsonl.gz" -out "$WORK/$ID.jsonl.gz.enc"

if ! gh release view ui-sessions >/dev/null 2>&1; then
  gh release create ui-sessions --prerelease --title "UI replay sessions" \
    --notes "Encrypted sessions for .github/workflows/ui-replay.yml, deleted after each run."
fi
gh release upload ui-sessions "$WORK/$ID.jsonl.gz.enc" --clobber
gh workflow run ui-replay.yml -f session="$ID.jsonl.gz" -f limit="$LIMIT"
sleep 5
gh run list -w ui-replay.yml -L 1
