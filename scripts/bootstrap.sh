#!/usr/bin/env bash
# Installs EditDay's external tools. Whisper models are downloaded in Phase 2 (eday doctor reports them).
set -euo pipefail
command -v brew >/dev/null || { echo "Homebrew required: https://brew.sh" >&2; exit 1; }
for f in xcodegen whisper-cpp ffmpeg; do
  brew list --formula "$f" >/dev/null 2>&1 || brew install "$f"
done
[ -f "$(dirname "$0")/../.env" ] || echo "Next: cp .env.example .env and fill in keys"
echo "Done. Run: swift run eday doctor"
