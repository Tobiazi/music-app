#!/usr/bin/env bash
# Builds an unsigned Musa IPA. SideStore signs it on the phone.
# Usage: scripts/build_ipa.sh <version> <build-number>
# Needs macOS with Xcode and XcodeGen. Writes build/Musa-<version>.ipa.
set -euo pipefail

VERSION=$1
BUILD=$2
cd "$(dirname "$0")/.."

xcodegen generate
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
  build

APP=build/derived/Build/Products/Release-iphoneos/Musa.app
rm -rf build/Payload "build/Musa-$VERSION.ipa"
mkdir -p build/Payload
cp -R "$APP" build/Payload/
(cd build && zip -qry "Musa-$VERSION.ipa" Payload)
echo "Built build/Musa-$VERSION.ipa ($(du -h "build/Musa-$VERSION.ipa" | cut -f1))"
