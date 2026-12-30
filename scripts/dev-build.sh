#!/bin/bash
# Development helper: builds or tests the DuoLoom scheme and prints only diagnostics.
# Usage: scripts/dev-build.sh [build|test|build-for-testing|test-without-building] [Debug|Release] [extra xcodebuild args…]
# Example: scripts/dev-build.sh test -only-testing:DuoLoomTests/ComposeGateTests
# `test` runs the unit tests only. The live suite that takes keyboard focus is run by
# scripts/test-live.sh.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
action="${1:-build}"
[[ $# -gt 0 ]] && shift
configuration=Debug
# A build setting such as NAME=value can be the first argument after the action.
case "${1:-}" in
  Debug|Release) configuration="$1"; shift ;;
esac
log="build/xcodebuild-${action}.log"
mkdir -p build
# Compile the test host and the test bundle for the same Mac that runs them.
# A plain Release build still uses the generic destination for both architectures.
destination='generic/platform=macOS'
case "$action" in
  test|build-for-testing|test-without-building) destination="platform=macOS,arch=$(uname -m)" ;;
esac
xcodebuild -project DuoLoom.xcodeproj -scheme DuoLoom -configuration "$configuration" \
  -destination "$destination" -derivedDataPath build/DerivedData "$action" "$@" >"$log" 2>&1
status=$?
grep -E "(error|warning): |\*\* [A-Z ]+ \*\*|Test Suite .* (passed|failed)|✘|✔ Test run|Test run with|Executed [0-9]+ tests" "$log" | grep -v "^ld: warning: .*dSYM" | sort -u | head -80
echo "xcodebuild exit status: $status (full log: $log)"
exit $status
