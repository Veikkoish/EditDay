#!/usr/bin/env bash
# Builds tiny disposable projects for UI tests: scripts/make-ui-fixture.sh <empty-dir> [count]
# Without a count: one project, projects/uitest. With one: projects/case-01, case-02, … (identical, one per test).
# Each has an 8 s synthetic talking clip (ffmpeg testsrc + tone) with a scripted 14-word transcript, one photo
# overlay (words 6-9) and one 6 s audio track at 1 s. home/ points the library at them. Never touches user media.
set -euo pipefail
OUT="${1:?usage: make-ui-fixture.sh <empty-dir> [count]}"
COUNT="${2:-}"
[[ "$OUT" == /* ]] || OUT="$PWD/$OUT"
cd "$(dirname "$0")/.."
if [ $# -gt 1 ] && ! [[ "$COUNT" =~ ^[1-9][0-9]*$ ]]; then
  echo "error: count must be a whole number above 0, not '$COUNT'" >&2
  exit 2
fi
if [ -n "$(ls -A "$OUT" 2>/dev/null)" ]; then
  echo "error: $OUT is not empty" >&2
  exit 1
fi
EDAY=".build/debug/eday"
# swift build reports compile errors on stdout.
BUILD="$(swift build --product eday 2>&1)" || { echo "$BUILD" >&2; exit 1; }
mkdir -p "$OUT/home" "$OUT/projects"
export EDITDAY_HOME="$OUT/home"
# Without this the app would list the user's own projects.
printf '{"projectsDir": "%s"}\n' "$OUT/projects" >"$OUT/home/config.json"
ffmpeg -v error -y -f lavfi -i testsrc2=s=270x480:r=30:d=8 -f lavfi -i sine=f=300:d=8 \
  -c:v libx264 -preset ultrafast -crf 38 -pix_fmt yuv420p -c:a aac -b:a 32k -shortest "$OUT/talk.mp4"
# One independent 6 s audio track (starts at 1 s) so audio-lane tests have something to trim.
ffmpeg -v error -y -f lavfi -i sine=f=440:d=6 -c:a aac -b:a 32k "$OUT/tone.m4a"
ffmpeg -v error -y -f lavfi -i color=c=0x3366cc:s=270x270 -frames:v 1 "$OUT/photo.png"

make_project() {
  local P="$OUT/projects/$1"
  "$EDAY" new "$1" --projects-dir "$OUT/projects" >/dev/null
  "$EDAY" ingest "$OUT/talk.mp4" --copy --project "$P" >/dev/null
  # The audio track goes in before the next history step, so undo keeps it.
  python3 - "$P" "$OUT/tone.m4a" <<'PY'
import json, os, shutil, sys, uuid
proj, tone = sys.argv[1], sys.argv[2]
path = os.path.join(proj, "project.json")
d = json.load(open(path))
words = "this is a short test clip for the editor and it has fourteen words".split()
out = [{"confidence": 0.99, "start": round(0.4 + i * 0.45, 2), "end": round(0.4 + i * 0.45 + 0.35, 2), "text": w}
       for i, w in enumerate(words)]
json.dump({"engine": "whisper", "language": "en", "model": "fixture", "source": d["sources"][0]["id"], "words": out},
          open(os.path.join(proj, "derived/words.json"), "w"), indent=1)
tid = str(uuid.uuid4()).upper()
asset = f"assets/audio/{tid}.m4a"
os.makedirs(os.path.join(proj, "assets/audio"), exist_ok=True)
shutil.copy(tone, os.path.join(proj, asset))
level = {"gainDB": 0, "muted": False}
d["audioMix"] = {"camera": level, "tracks": [{"id": tid, "name": "tone.m4a", "asset": asset, "offset": 1.0,
                                              "sourceDuration": 6.0, "level": level}]}
json.dump(d, open(path, "w"), indent=2, sort_keys=True)
PY
  "$EDAY" captions --project "$P" >/dev/null
  "$EDAY" cutaway add --project "$P" --start-word 6 --end-word 9 --asset "$OUT/photo.png" >/dev/null
  # A real cut (head/tail trimmed) so per-clip controls (speed, zoom keyframes, colour) are available.
  "$EDAY" roughcut --project "$P" >/dev/null
}

if [ -z "$COUNT" ]; then
  make_project uitest
else
  # Newest first in the library, so case-01, case-02, … are at the top and need no scrolling.
  for i in $(seq "$COUNT" -1 1); do make_project "$(printf 'case-%02d' "$i")"; done
fi
