#!/bin/bash
# Sourced by the test runners from the project root, with pipefail enabled.
# The test host shares its bundle ID with a normal build. Never quit a running
# copy: even after a long idle period it may still have an unsaved draft.
host_id=$(xcodebuild -project DuoLoom.xcodeproj -target DuoLoom -configuration Debug -showBuildSettings |
  awk '$1 == "PRODUCT_BUNDLE_IDENTIFIER" { print $3 }') || exit $?
if [[ ! "$host_id" =~ ^[A-Za-z0-9.-]+$ ]]; then
  echo "Cannot identify the DuoLoom test host. Tests stopped." >&2
  exit 1
fi
require_duoloom_host_stopped() {
  swift -e '
    import AppKit
    let id = CommandLine.arguments[1]
    guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
        fputs("DuoLoom (\(id)) is running. Save any drafts and quit it before testing.\n", stderr)
        exit(2)
    }
  ' "$host_id"
}
