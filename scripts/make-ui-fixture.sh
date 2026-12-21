#!/usr/bin/env bash
# Builds a tiny disposable project for UI tests: scripts/make-ui-fixture.sh <out-dir>
# 8 s synthetic talking clip (ffmpeg testsrc + tone) with a scripted 14-word transcript one photo overlay (words 6-9) and one 6 s audio track at 1 s. Never touches user media.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?usage: make-ui-fixture.sh <out-dir>}"
EDAY=".build/debug/eday"
[ -x "$EDAY" ] || swift build --product eday >/dev/null
rm -rf "$OUT"; mkdir -p "$OUT/home"
export EDITDAY_HOME="$OUT/home"
ffmpeg -v error -y -f lavfi -i testsrc2=s=270x480:r=30:d=8 -f lavfi -i sine=f=300:d=8 \
  -c:v libx264 -preset ultrafast -crf 38 -pix_fmt yuv420p -c:a aac -b:a 32k -shortest "$OUT/talk.mp4"
P="$OUT/projects/uitest"
"$EDAY" new uitest --projects-dir "$OUT/projects" >/dev/null
"$EDAY" ingest "$OUT/talk.mp4" --copy --project "$P" >/dev/null
python3 - "$P" <<'PY'
import json, sys
words = "this is a short test clip for the editor and it has fourteen words".split()
src = json.load(open(sys.argv[1] + "/project.json"))["sources"][0]["id"]
out = [{"confidence": 0.99, "start": round(0.4 + i * 0.45, 2), "end": round(0.4 + i * 0.45 + 0.35, 2), "text": w}
       for i, w in enumerate(words)]
json.dump({"engine": "whisper", "language": "en", "model": "fixture", "source": src, "words": out},
          open(sys.argv[1] + "/derived/words.json", "w"), indent=1)
PY
# One independent 6 s audio track (starts at 1 s) so audio-lane tests have something to trim.
ffmpeg -v error -y -f lavfi -i sine=f=440:d=6 -c:a aac -b:a 32k "$OUT/tone.m4a"
python3 - "$P" "$OUT/tone.m4a" <<'PY'
import json, shutil, sys, uuid, os
proj, tone = sys.argv[1], sys.argv[2]
tid = str(uuid.uuid4()).upper()
asset = f"assets/audio/{tid}.m4a"
os.makedirs(os.path.join(proj, "assets/audio"), exist_ok=True)
shutil.copy(tone, os.path.join(proj, asset))
path = os.path.join(proj, "project.json")
d = json.load(open(path))
level = {"gainDB": 0, "muted": False}
d["audioMix"] = {"camera": level, "tracks": [{"id": tid, "name": "tone.m4a", "asset": asset, "offset": 1.0,
                                              "sourceDuration": 6.0, "level": level}]}
json.dump(d, open(path, "w"), indent=2, sort_keys=True)
PY
"$EDAY" captions --project "$P" >/dev/null
ffmpeg -v error -y -f lavfi -i color=c=0x3366cc:s=270x270 -frames:v 1 "$OUT/photo.png"
"$EDAY" cutaway add --project "$P" --start-word 6 --end-word 9 --asset "$OUT/photo.png" >/dev/null
# A real cut (head/tail trimmed) so per-clip controls (speed, zoom keyframes, colour) are available.
"$EDAY" roughcut --project "$P" >/dev/null
