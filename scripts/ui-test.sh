#!/usr/bin/env bash
# E2E UI tests: builds the app, makes disposable fixture projects, drives the real app with XCUITest.
# Usage: scripts/ui-test.sh [-only-testing:EditDayUITests/EditDayUITests/testName]
# Exits non-zero if the build or any test fails. Takes over the mouse and keyboard while it runs.
# Full log: .build-uitest/ui-test.log. Screenshots: scripts/ui-shots.sh exports them as PNGs (.build-uitest/shots).
set -euo pipefail
cd "$(dirname "$0")/.."
# A bundle ID of its own: tests never quit the installed app, and never read or change its settings.
BUNDLE_ID=com.fridaybuilds.EditDay.uitest
# Each test opens one of its own, also after a relaunch, so keep this above the number of tests.
PROJECTS=24

# macOS asks for a password before UI automation unless it was allowed once; without it the runner cannot start.
MODE="$(automationmodetool </dev/null 2>&1 || true)"
if grep -q "is disabled" <<<"$MODE" && grep -q "device requires user authentication" <<<"$MODE"; then
  echo "error: macOS Automation Mode is off, so UI tests cannot start. Allow it once (asks for an admin password):" >&2
  echo "  automationmodetool enable-automationmode-without-authentication" >&2
  exit 3
fi

# One run per Mac at a time: two would fight over the mouse.
if [ -z "${EDITDAY_UITEST_LOCKED:-}" ]; then
  export EDITDAY_UITEST_LOCKED=1
  status=0
  lockf -k -s -t 0 "${TMPDIR:-/tmp}/editday-uitest.lock" "scripts/ui-test.sh" "$@" || status=$?
  if [ "$status" = 75 ]; then echo "error: another UI test run is in progress" >&2; fi
  exit "$status"
fi

FIX="$(mktemp -d /tmp/editday-uitest.XXXXXX)"
trap 'rm -rf "${FIX:?}"' EXIT
scripts/make-ui-fixture.sh "$FIX" "$PROJECTS"
scripts/gen-xcodeproj.sh >/dev/null
mkdir -p .build-uitest
rm -rf .build-uitest/EditDayUITests.xcresult
# Same settings and window size every run. This is the test app's own domain, never the installed app's.
defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true

start=$SECONDS
status=0
TEST_RUNNER_EDITDAY_FIXTURE="$FIX" caffeinate -di xcodebuild test -project EditDay.xcodeproj -scheme EditDay \
  -destination 'platform=macOS' -derivedDataPath .build-uitest EDITDAY_BUNDLE_ID="$BUNDLE_ID" \
  -resultBundlePath .build-uitest/EditDayUITests.xcresult "$@" >.build-uitest/ui-test.log 2>&1 || status=$?
grep -E "error:|failed|Test Case.*(passed|failed)|TEST (SUCCEEDED|FAILED)|Executed|EditDay UI tests:" \
  .build-uitest/ui-test.log || true
echo "ui-test.sh: $((SECONDS - start)) s, exit $status"
exit "$status"
