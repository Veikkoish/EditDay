#!/usr/bin/env bash
# Build EditDay.app, install it to /Applications and open it.
set -euo pipefail
cd "$(dirname "$0")"

scripts/gen-xcodeproj.sh
xcodebuild -project EditDay.xcodeproj -scheme EditDay -configuration Debug \
  -derivedDataPath .build-xcode build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true

APP=".build-xcode/Build/Products/Debug/EditDay.app"
[ -d "$APP" ] || { echo "Build failed: $APP missing"; exit 1; }

# Quit a running copy, then replace it.
osascript -e 'tell application "EditDay" to quit' >/dev/null 2>&1 || true
sleep 1
rm -rf /Applications/EditDay.app
ditto "$APP" /Applications/EditDay.app
xattr -cr /Applications/EditDay.app
# Ad-hoc sign so macOS will launch it (build itself is unsigned); non-fatal.
codesign --force --deep --sign - /Applications/EditDay.app >/dev/null 2>&1 || echo "note: ad-hoc signing skipped"

open /Applications/EditDay.app
echo "Installed and opened /Applications/EditDay.app"
