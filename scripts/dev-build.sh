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
if [[ $# -gt 0 && "$1" != -* ]]; then
  configuration="$1"
  shift
fi
log="build/xcodebuild-${action}.log"
mkdir -p build
# Tests run on this Mac; plain builds use the generic destination so Release is universal.
destination='generic/platform=macOS'
[[ "$action" == test* ]] && destination="platform=macOS,arch=$(uname -m)"
xcodebuild -project DuoLoom.xcodeproj -scheme DuoLoom -configuration "$configuration" \
  -destination "$destination" -derivedDataPath build/DerivedData "$action" "$@" >"$log" 2>&1
status=$?
grep -E "(error|warning): |\*\* [A-Z ]+ \*\*|Test Suite .* (passed|failed)|✘|✔ Test run|Test run with|Executed [0-9]+ tests" "$log" | grep -v "^ld: warning: .*dSYM" | sort -u | head -80
echo "xcodebuild exit status: $status (full log: $log)"
exit $status
