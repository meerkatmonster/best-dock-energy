#!/usr/bin/env bash
# Runs the app tests of the fork: every TokenBar suite and the upstream suites listed in Scripts/tokenbar_app_tests.txt.
# GitHub runs the same script. Needs full Xcode. Arguments go to `swift build`, for example --jobs 4.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# No inherited credentials, no Keychain, and no real session files in the tests.
source Scripts/test_environment.sh

FILTERS=$(python3 Scripts/tokenbar_test_run.py filters)
swift build --disable-sandbox --build-tests "$@"

# The tests get a home folder of their own, as upstream's runner gives them.
TEST_HOME=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/tokenbar-app-test.XXXXXX")" && pwd -P)
trap 'rm -rf "$TEST_HOME"' EXIT
# Every program runs, so one failure does not hide another.
STATUS=0
while IFS= read -r FILTER; do
  HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" \
    python3 Scripts/tokenbar_test_run.py run -- \
    swift test --disable-sandbox --skip-build --filter "$FILTER" </dev/null || STATUS=$?
done <<< "$FILTERS"
exit "$STATUS"
