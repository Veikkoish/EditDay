#!/usr/bin/env bash
# Export the PNG screenshots from the last scripts/ui-test.sh run: scripts/ui-shots.sh [empty-dir]
set -euo pipefail
OUT="${1:-}"
if [ -n "$OUT" ]; then
  # A folder of the caller's is only ever filled, never cleared.
  [[ "$OUT" == /* ]] || OUT="$PWD/$OUT"
  if [ -n "$(ls -A "$OUT" 2>/dev/null)" ]; then echo "error: $OUT is not empty" >&2; exit 1; fi
fi
cd "$(dirname "$0")/.."
OUT="${OUT:-.build-uitest/shots}"
rm -rf "$OUT"; mkdir -p "$OUT/raw"
xcrun xcresulttool export attachments --path .build-uitest/EditDayUITests.xcresult --output-path "$OUT/raw" >/dev/null
python3 - "$OUT" <<'PY'
import json, shutil, sys, re
out = sys.argv[1]
for test in json.load(open(out + "/raw/manifest.json")):
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName", "")
        if name.endswith(".png"):
            shutil.copy(f"{out}/raw/{a['exportedFileName']}", f"{out}/{re.sub(r'_0_[0-9A-F-]+', '', name)}")
            print(f"{out}/{re.sub(r'_0_[0-9A-F-]+', '', name)}")
PY
rm -rf "$OUT/raw"
