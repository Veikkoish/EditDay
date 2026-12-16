#!/usr/bin/env bash
# Generates EditDay.xcodeproj from project.yml (the .xcodeproj is gitignored, ADR 0006).
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate --spec project.yml --quiet
echo "Generated EditDay.xcodeproj"
