#!/usr/bin/env bash
# Formats/lints Swift sources with the Xcode toolchain's swift-format.
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-lint}"   # lint | format
if [ "$mode" = format ]; then
  xcrun swift-format format --in-place --recursive Sources Tests App
else
  xcrun swift-format lint --recursive Sources Tests App
fi
