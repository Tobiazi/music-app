#!/usr/bin/env bash
# Builds an unsigned Musa IPA. SideStore signs it on the phone.
# Usage: scripts/build_ipa.sh <version> <build-number>
# Needs macOS with Xcode and XcodeGen. Writes build/Musa-<version>.ipa and
# build/Musa-<version>-symbols.zip.
set -euo pipefail

VERSION=$1
BUILD=$2
cd "$(dirname "$0")/.."

xcodegen generate
# The symbols are left out of the app and the widget, which don't use them.
# Xcode does that for an archive, and for a build only when it's told to. They
# go into dSYM files first, which turn a crash report's addresses into names.
xcodebuild \
  -project Musa.xcodeproj \
  -scheme Musa \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/derived \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEBUG_INFORMATION_FORMAT=dwarf-with-dsym \
  DEPLOYMENT_POSTPROCESSING=YES \
  STRIP_INSTALLED_PRODUCT=YES \
  STRIP_STYLE=non-global \
  STRIPFLAGS=-S \
  build

PRODUCTS=build/derived/Build/Products/Release-iphoneos
SYMBOLS="Musa-$VERSION-symbols.zip"
rm -rf build/Payload "build/Musa-$VERSION.ipa" "build/$SYMBOLS"
mkdir -p build/Payload
cp -R "$PRODUCTS/Musa.app" build/Payload/

uuid() { xcrun dwarfdump --uuid "$1" | awk '{print $2}'; }

# Both programs must still be whole, and their dSYM files must belong to them.
APP=build/Payload/Musa.app
for pair in \
  "$APP/Musa $PRODUCTS/Musa.app.dSYM" \
  "$APP/PlugIns/MusaWidgets.appex/MusaWidgets $PRODUCTS/MusaWidgets.appex.dSYM"; do
  read -r binary dsym <<<"$pair"
  if ! file "$binary" | grep -q "Mach-O 64-bit executable arm64" || [ "$(xcrun lipo -archs "$binary")" != "arm64" ]; then
    echo "$binary isn't an arm64 program:" >&2
    file "$binary" >&2
    exit 1
  fi
  if [ -z "$(uuid "$binary")" ] || [ "$(uuid "$binary")" != "$(uuid "$dsym")" ]; then
    echo "$dsym doesn't belong to $binary" >&2
    exit 1
  fi
  echo "$(basename "$binary"): $(wc -c < "$binary" | tr -d ' ') bytes"
done

(cd "$PRODUCTS" && zip -qry "$OLDPWD/build/$SYMBOLS" Musa.app.dSYM MusaWidgets.appex.dSYM)
(cd build && zip -qry "Musa-$VERSION.ipa" Payload)
echo "Built build/Musa-$VERSION.ipa ($(du -h "build/Musa-$VERSION.ipa" | cut -f1))"
