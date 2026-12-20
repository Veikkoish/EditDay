#!/usr/bin/env bash
# E2E UI tests: builds the app, makes a disposable fixture project, drives the real app with XCUITest.
# Usage: scripts/ui-test.sh [-only-testing:EditDayUITests/EditDayUITests/testName]
# Screenshots: scripts/ui-shots.sh exports them as PNGs (.build-uitest/shots).
set -euo pipefail
cd "$(dirname "$0")/.."
FIX="$(mktemp -d /tmp/editday-uitest.XXXXXX)"
trap 'rm -rf "$FIX"' EXIT
scripts/make-ui-fixture.sh "$FIX"
scripts/gen-xcodeproj.sh >/dev/null
rm -rf .build-uitest/EditDayUITests.xcresult
TEST_RUNNER_EDITDAY_FIXTURE="$FIX" xcodebuild test -project EditDay.xcodeproj -scheme EditDay \
  -destination 'platform=macOS' -derivedDataPath .build-uitest \
  -resultBundlePath .build-uitest/EditDayUITests.xcresult "$@" 2>&1 \
  | grep -E "error:|failed|Test Case.*(passed|failed)|TEST (SUCCEEDED|FAILED)|Executed" || true
