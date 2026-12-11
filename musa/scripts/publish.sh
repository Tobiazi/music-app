#!/usr/bin/env bash
# Publishes a built IPA to the public musa-releases repo and updates its
# SideStore source. Runs in GitHub Actions after build_ipa.sh.
#
# Env: VERSION, BUILD, RELEASES_DEPLOY_KEY (write deploy key of musa-releases).
#
# musa-releases is rewritten as a single commit each time, so old IPAs don't
# pile up in its git history. It keeps the newest 3 versions.
set -euo pipefail
: "${VERSION:?}" "${BUILD:?}" "${RELEASES_DEPLOY_KEY:?}"

HERE=$(cd "$(dirname "$0")" && pwd)
MUSA=$(dirname "$HERE")
IPA="$MUSA/build/Musa-$VERSION.ipa"
NAME="Musa-$VERSION-$BUILD.ipa"
RAW=https://raw.githubusercontent.com/Tobiazi/musa-releases/main

KEY_DIR=$(mktemp -d)
trap 'rm -rf "$KEY_DIR"' EXIT
printf '%s\n' "$RELEASES_DEPLOY_KEY" > "$KEY_DIR/key"
chmod 600 "$KEY_DIR/key"
export GIT_SSH_COMMAND="ssh -i $KEY_DIR/key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"

WORK=$(mktemp -d)
git clone --depth 1 git@github.com:Tobiazi/musa-releases.git "$WORK/rel"
cd "$WORK/rel"
# The push below replaces main, so only if nobody published meanwhile.
CLONED=$(git rev-parse HEAD)

mkdir -p ipa
cp "$IPA" "ipa/$NAME"
cp "$MUSA/Musa/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png" icon.png
KEEP=$(python3 "$HERE/update_source.py" source.json \
  --version "$VERSION" --build "$BUILD" --ipa "ipa/$NAME" \
  --download-url "$RAW/ipa/$NAME")
for f in ipa/*.ipa; do
  grep -qxF "$(basename "$f")" <<<"$KEEP" || rm -f "$f"
done

git config user.name "musa-ci"
git config user.email "musa-ci@users.noreply.github.com"
git checkout -q --orphan publish
git add -A
git commit -q -m "Musa $VERSION (build $BUILD)"
git push -q --force-with-lease="main:$CLONED" origin publish:main
echo "Published $NAME. Source: $RAW/source.json"
