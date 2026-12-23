#!/usr/bin/env bash
# Checks Swift files with the Xcode toolchain's swift-format and .swift-format.
#   lint.sh [base]          findings on lines changed since <base> (default: where this branch left main), new files included
#   lint.sh all             every finding in the code base
#   lint.sh format <file>…  rewrites the named files only; the layout rules below would change most of a file
# Exits 1 when there are findings.
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-}"
if [ "$mode" = format ]; then
  shift
  [ $# -gt 0 ] || { echo "error: name the files to format" >&2; exit 2; }
  exec xcrun swift-format format --in-place --configuration .swift-format "$@"
fi
python3 - "$mode" <<'PY'
import collections, re, subprocess, sys

# Layout findings cannot be switched off in .swift-format and disagree with the compact style used here.
LAYOUT = {"AddLines", "Indentation", "RemoveLine", "TrailingComma"}
FOLDERS = ["Sources", "Tests", "App", "Package.swift"]


def run(*command, ok=(0,)):
    done = subprocess.run(command, capture_output=True, text=True)
    if done.returncode not in ok:
        sys.exit(f"error: {' '.join(command[:4])}…: {done.stderr.strip()}")
    return done


mode = sys.argv[1]
changed = None  # file -> changed line numbers; None = every line
if mode == "all":
    files = FOLDERS
else:
    base = mode or run("git", "merge-base", "HEAD", "main").stdout.strip()
    changed = collections.defaultdict(set)
    name = None
    for line in run("git", "diff", "-U0", "--no-ext-diff", "--no-color", base, "--", *FOLDERS).stdout.splitlines():
        if line.startswith("+++ "):
            name = line[6:] if line.startswith("+++ b/") else None
        elif (hunk := re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)) and name:
            start, count = int(hunk[1]), int(hunk[2] or 1)
            changed[name].update(range(start, start + count))
    for name in run("git", "ls-files", "--others", "--exclude-standard", "--", *FOLDERS).stdout.splitlines():
        changed[name] = None
    files = sorted(f for f in changed if f.endswith(".swift"))
    if not files:
        sys.exit(print("no changed Swift files"))

result = run("xcrun", "swift-format", "lint", "--configuration", ".swift-format", "--parallel", "--recursive", *files, ok=(0, 1))
found = 0
for line in result.stderr.splitlines():
    match = re.match(r"(.+?):(\d+):\d+: (warning|error): (?:\[(\w+)\])?", line)
    if not match:
        if line.startswith("error"):
            found += 1
            print(line)
        continue
    name, number, _, rule = match.groups()
    if rule in LAYOUT:
        continue
    if changed is not None:
        lines = changed.get(name, set())
        if lines is not None and int(number) not in lines:
            continue
    found += 1
    print(line)
print(f"{found} finding{'' if found == 1 else 's'}")
sys.exit(1 if found else 0)
PY
