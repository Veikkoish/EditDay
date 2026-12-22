#!/usr/bin/env bash
# Installs the global EditDay Claude Code skills (`editday`, `editday-color`).
set -euo pipefail
cd "$(dirname "$0")/.."
root=integrations/claude-code/skills
for src in "$root"/*/; do
  name="$(basename "$src")"
  dst="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}/$name"
  [ -f "$src/SKILL.md" ] || { echo "skill source missing: $src/SKILL.md" >&2; exit 1; }
  mkdir -p "$dst"
  cp "$src/SKILL.md" "$dst/SKILL.md"
  echo "Installed $name skill to $dst"
done
