#!/usr/bin/env bash
# Build Codesaver.saver and install it into DEST (default: ~/Library/Screen Savers).
# Built on each machine with the Xcode Command Line Tools (clang + macOS SDK), so
# there's no binary to download or notarize; ad-hoc signed, which legacyScreenSaver
# accepts. Needs codesaver's npm assets (@highlightjs/cdn-assets) installed.
#   saver/build.sh                 # build + install for this user
#   saver/build.sh /tmp/out        # build into another folder
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$(dirname "$HERE")"   # codesaver/
DEST="${1:-$HOME/Library/Screen Savers}"

# Same lookup as server.py's find_asset_dir(): local node_modules, or hoisted to a
# monorepo root.
ASSETS="" d="$APP"
while :; do
  if [ -d "$d/node_modules/@highlightjs/cdn-assets" ]; then ASSETS="$d/node_modules/@highlightjs/cdn-assets"; break; fi
  [ "$d" = / ] && break
  d="$(dirname "$d")"
done
if [ -z "$ASSETS" ]; then
  echo "codesaver: highlight.js assets missing — run 'npm install' in $APP first." >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
C="$WORK/Codesaver.saver/Contents"
mkdir -p "$C/MacOS" "$C/Resources/vendor/styles"

clang -bundle -fobjc-arc -O2 -Wall -mmacosx-version-min=13.0 \
  -framework Cocoa -framework ScreenSaver -framework WebKit \
  -o "$C/MacOS/Codesaver" "$HERE/CodesaverView.m"
cp "$HERE/Info.plist" "$C/Info.plist"
cp "$APP/index.html" "$APP/filters.json" "$C/Resources/"
cp "$ASSETS/highlight.min.js" "$C/Resources/vendor/"
cp "$ASSETS"/styles/*.min.css "$C/Resources/vendor/styles/"
codesign --force --sign - "$WORK/Codesaver.saver" 2>/dev/null

mkdir -p "$DEST"
rm -rf "$DEST/Codesaver.saver"
mv "$WORK/Codesaver.saver" "$DEST/"
echo "Built $DEST/Codesaver.saver"
