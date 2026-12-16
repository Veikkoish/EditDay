#!/usr/bin/env bash
# Installs the global `editday` Claude Code skill (content written in Phase 4).
set -euo pipefail
cd "$(dirname "$0")/.."
src=integrations/claude-code/skills/editday
dst="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}/editday"
[ -f "$src/SKILL.md" ] || { echo "skill source missing: $src/SKILL.md" >&2; exit 1; }
mkdir -p "$dst"
cp "$src/SKILL.md" "$dst/SKILL.md"
echo "Installed editday skill to $dst"
