#!/bin/bash
# Runs the focus hand-back measurements (decision D11). Starts four probe apps
# (scripts/focus-probe.swift) that stand in for the apps the user works in, then the
# opt-in live suite FocusHandBackProbe, which drives the sandboxed DuoLoom between them.
# Like scripts/test-live.sh it takes keyboard focus, so it waits until the Mac is idle.
#
# Usage: scripts/test-focus-probes.sh ['test name()']
#   scripts/test-focus-probes.sh 'resummonMatrix()'
#   Pinyin tests use the same input source and opt-in rules as scripts/test-live.sh.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
out=build/focus-probes
mkdir -p "$out"
xcrun swiftc -O scripts/focus-probe.swift -o "$out/FocusProbe" || exit $?

pids=()
trap 'kill "${pids[@]}" 2>/dev/null' EXIT
for label in A B C D; do
  # A name of its own per probe, so each shows up as a different app.
  cp "$out/FocusProbe" "$out/FocusProbe$label"
  "$out/FocusProbe$label" "$label" --background >"$out/probe$label.log" 2>&1 &
  pids+=($!)
done
export TEST_RUNNER_DUOLOOM_FOCUS_PROBE_PIDS="$(IFS=,; echo "${pids[*]}")"

scripts/test-live.sh "-only-testing:DuoLoomTests/FocusHandBackProbe${1:+/$1}"
status=$?
# dev-build.sh normally prints only failures and the total. Surface skipped probes too.
if [[ "$status" -eq 0 ]]; then
  grep -E 'Test ".*" skipped' build/xcodebuild-test-without-building.log >&2
fi
grep -h "DUOLOOM-D11" build/xcodebuild-test-without-building.log | sed 's/^DUOLOOM-D11 //' >"$out/host.log"
echo "What DuoLoom saw: $out/host.log. What the probes saw: $out/probe[A-D].log"
exit $status
