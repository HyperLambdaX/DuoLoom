#!/bin/bash
# Runs all tests including the live suite, which drives the real sandboxed app: it shows
# DuoLoom's windows, takes keyboard focus and types through the current input method.
# Keys pressed elsewhere while it runs would land in the test windows, so the script
# builds first and then waits until the Mac has been idle for a few seconds.
#
# Usage: scripts/test-live.sh [extra xcodebuild args…]
#   DUOLOOM_LIVE_SYSTEM_TESTS=1 scripts/test-live.sh   # may switch the input source to Pinyin
#   DUOLOOM_EXPECT_HOTKEY_CONFLICT=1 scripts/test-live.sh "-only-testing:DuoLoomTests/LiveAppTests/externalHotKeyConflict()"
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
idle_seconds() {
  ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }'
}
required="${DUOLOOM_IDLE_SECONDS:-8}"

source scripts/test-host.sh || exit $?
require_duoloom_host_stopped || exit $?
scripts/dev-build.sh build-for-testing || exit $?
printf 'Waiting until the keyboard and mouse have been idle for %s s (the live tests take keyboard focus for about a minute)…\n' "$required"
until [[ "$(idle_seconds)" -ge "$required" ]]; do sleep 1; done
# A copy may have started during the build or the idle wait.
require_duoloom_host_stopped || exit $?
echo 'Starting. Please do not touch the keyboard or mouse until the tests finish.'

export TEST_RUNNER_DUOLOOM_LIVE_TESTS=1
[[ -n "${DUOLOOM_LIVE_SYSTEM_TESTS:-}" ]] && export TEST_RUNNER_DUOLOOM_LIVE_SYSTEM_TESTS="$DUOLOOM_LIVE_SYSTEM_TESTS"
[[ -n "${DUOLOOM_EXPECT_HOTKEY_CONFLICT:-}" ]] && export TEST_RUNNER_DUOLOOM_EXPECT_HOTKEY_CONFLICT="$DUOLOOM_EXPECT_HOTKEY_CONFLICT"
started=$SECONDS
scripts/dev-build.sh test-without-building "$@"
status=$?
# The tests' own events stay inside the app and do not reset the idle time.
if [[ "$(idle_seconds)" -lt $((SECONDS - started)) ]]; then
  echo 'The keyboard or mouse was used during the run: a failure about key focus may come from that.'
else
  echo 'No keyboard or mouse input during the run.'
fi
exit $status
