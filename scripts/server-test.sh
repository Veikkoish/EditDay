#!/usr/bin/env bash
# Tests the home server, one process for each file of tests. Python only; see server/README.md.
set -uo pipefail
cd "$(dirname "$0")/../server"
folder="$(mktemp -d)"
trap 'rm -rf "$folder"' EXIT
for file in tests/test_*.py; do
  name="$(basename "$file" .py)"
  { "${PYTHON:-python3}" -B -m unittest "tests.$name" >"$folder/$name" 2>&1; echo $? >"$folder/$name.status"; } &
done
wait
bad=0
for file in "$folder"/*.status; do
  name="${file%.status}"
  if [ "$(cat "$file")" = 0 ]; then echo "$(basename "$name"): $(tail -3 "$name" | tr '\n' ' ')"; else cat "$name"; bad=1; fi
done
exit $bad
