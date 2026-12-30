#!/usr/bin/env bash
# Build EditDay.app, install it to /Applications and open it. A failed build leaves the installed app alone.
set -euo pipefail
cd "$(dirname "$0")"

app="/Applications/EditDay.app"
new="/Applications/.EditDay-new.app"
log="$(mktemp /tmp/editday-build.XXXXXX)"
trap 'rm -rf "$new"' EXIT

scripts/gen-xcodeproj.sh
if ! xcodebuild -project EditDay.xcodeproj -scheme EditDay -configuration Debug -destination 'platform=macOS' \
    -derivedDataPath .build-xcode build >"$log" 2>&1; then
  grep -E "error:|BUILD FAILED" "$log" || true
  echo "Build failed, nothing installed. Log: $log" >&2
  exit 1
fi
rm -f "$log"

# Everything is ready before the old copy goes. Ad-hoc signed so that macOS launches it.
rm -rf "$new"
ditto .build-xcode/Build/Products/Debug/EditDay.app "$new"
xattr -cr "$new"
codesign --force --deep --sign - "$new" 2>/dev/null
codesign --verify --deep --strict "$new"

running() { pgrep -f "^$app/Contents/MacOS/EditDay" >/dev/null; }
if running; then
  osascript -e 'tell application "EditDay" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 40); do running || break; sleep 0.5; done
  if running; then echo "EditDay did not quit (is it asking something or exporting?). Nothing installed." >&2; exit 1; fi
fi
rm -rf "$app"
mv "$new" "$app"
open "$app"
echo "Installed and opened $app"
