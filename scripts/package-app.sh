#!/bin/bash
# Build and ad-hoc sign a local copy. Never installs the app.
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
output_dir="${1:-/tmp/editday-dist-$$}"
if [[ "$output_dir" != /* ]]; then output_dir="$PWD/$output_dir"; fi
bundle="$output_dir/EditDay.app"
if [[ -e "$bundle" ]]; then
  echo "Refusing to overwrite $bundle" >&2
  exit 1
fi
cd "$repo_root"
scripts/gen-xcodeproj.sh
build_log="$(mktemp /tmp/editday-package.XXXXXX)"
if ! xcodebuild -project EditDay.xcodeproj -scheme EditDay -destination 'platform=macOS' \
    -derivedDataPath .build-xcode build >"$build_log" 2>&1; then
  rg 'error:|failed' "$build_log" || true
  echo "Build log: $build_log" >&2
  exit 1
fi
mkdir -p "$output_dir"
ditto .build-xcode/Build/Products/Debug/EditDay.app "$bundle"
xattr -cr "$bundle"
codesign --force --deep --sign - "$bundle"
codesign --verify --deep --strict "$bundle"
printf '%s\n' "$bundle"
