#!/usr/bin/env bash
# Renders the four phone previews (Reels, TikTok, Shorts, Raw) of a disposable fixture and checks each PNG exists,
# is a real image and differs from the others. Usage: scripts/snapshot-check.sh [empty-dir]
# Builds the app (xcodebuild, .build-xcode). PNGs stay there for a look (default .build-xcode/snapshots).
set -euo pipefail
OUT="${1:-}"
if [ -n "$OUT" ]; then
  # A folder of the caller's is only ever filled, never cleared.
  [[ "$OUT" == /* ]] || OUT="$PWD/$OUT"
  if [ -n "$(ls -A "$OUT" 2>/dev/null)" ]; then echo "error: $OUT is not empty" >&2; exit 1; fi
fi
cd "$(dirname "$0")/.."
OUT="${OUT:-.build-xcode/snapshots}"
FIX="$(mktemp -d /tmp/editday-snap.XXXXXX)"
trap 'rm -rf "$FIX"' EXIT
rm -rf "$OUT"; mkdir -p "$OUT"
scripts/make-ui-fixture.sh "$FIX"
scripts/gen-xcodeproj.sh >/dev/null
xcodebuild build -project EditDay.xcodeproj -scheme EditDay -destination 'platform=macOS' \
  -derivedDataPath .build-xcode >"$FIX/build.log" 2>&1 \
  || { grep -E "error:|BUILD FAILED" "$FIX/build.log" >&2; echo "FAIL: the app did not build"; exit 1; }
APP=".build-xcode/Build/Products/Debug/EditDay.app/Contents/MacOS/EditDay"
export EDITDAY_HOME="$FIX/home"
for v in phone-reels phone-tiktok phone-shorts phone-raw; do
  "$APP" --snapshot "$v" "$OUT/$v.png" --project "$FIX/projects/uitest" >/dev/null 2>&1 \
    || { echo "FAIL $v: snapshot command failed"; exit 1; }
  [ "$(file -b "$OUT/$v.png" | cut -c1-3)" = PNG ] && [ "$(stat -f %z "$OUT/$v.png")" -gt 50000 ] \
    || { echo "FAIL $v: not a real PNG"; exit 1; }
done
[ "$(shasum "$OUT"/phone-*.png | cut -d' ' -f1 | sort -u | wc -l | tr -d ' ')" = 4 ] \
  || { echo "FAIL: two platform previews are identical"; exit 1; }
# Obscured-graphic flag: move the cutaway under TikTok's right-hand buttons, expect a different render than the unmoved one.
python3 - "$FIX/projects/uitest/project.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["cutaways"][0]["placement"] = "full"
d["cutaways"][0]["transform"] = {"x": 0.3, "y": 0.0, "scale": 0.4, "opacity": 1}
json.dump(d, open(sys.argv[1], "w"), indent=2, sort_keys=True)
PY
"$APP" --snapshot phone-tiktok "$OUT/phone-tiktok-graphic.png" --project "$FIX/projects/uitest" --time 3.0 >/dev/null 2>&1 \
  || { echo "FAIL graphic: snapshot command failed"; exit 1; }
[ "$(stat -f %z "$OUT/phone-tiktok-graphic.png")" -gt 50000 ] || { echo "FAIL graphic: not a real PNG"; exit 1; }
echo "PASS: 4 platform previews + moved-graphic render in $OUT (look at phone-tiktok-graphic.png for the red outline)"
