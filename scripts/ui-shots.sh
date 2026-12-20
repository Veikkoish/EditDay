#!/usr/bin/env bash
# Export the PNG screenshots from the last scripts/ui-test.sh run: scripts/ui-shots.sh [out-dir]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-.build-uitest/shots}"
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
