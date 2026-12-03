#!/usr/bin/env bash
# Fetches a recorded session from musa-stats on the macbook, removes the email
# address and stream URLs, uploads it to the ui-sessions release of this repo
# and starts the UI replay workflow. Run on the PC.
# Usage: musa/uitest/replay.sh [SESSION_ID] [LIMIT]
#        Without an id it takes the newest session.
set -euo pipefail
cd "$(dirname "$0")"

REMOTE=koodailu-redi/musa-stats/debug-sessions
# Only finished uploads: the server writes to a .part file first.
ID=${1:-$(ssh macbook "cd $REMOTE && ls -t -- *.jsonl.gz | head -1" | sed 's/\.jsonl\.gz$//')}
LIMIT=${2:-0}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

scp -q "macbook:$REMOTE/$ID.jsonl.gz" "$WORK/raw.jsonl.gz"
python3 scrub.py "$WORK/raw.jsonl.gz" "$WORK/$ID.jsonl.gz"

if ! gh release view ui-sessions >/dev/null 2>&1; then
  gh release create ui-sessions --prerelease --title "UI replay sessions" \
    --notes "Sessions recorded with Musa's developer options, for .github/workflows/ui-replay.yml. Safe to delete."
fi
gh release upload ui-sessions "$WORK/$ID.jsonl.gz" --clobber
gh workflow run ui-replay.yml -f session="$ID.jsonl.gz" -f limit="$LIMIT"
sleep 5
gh run list -w ui-replay.yml -L 1
