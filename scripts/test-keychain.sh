#!/bin/bash
# Checks how DuoLoom replaces a key when an earlier build stored it and when the keychain is
# locked (P05). It runs the product code in two programs with different signatures on a
# throwaway keychain. A home directory of its own keeps the keychain settings and the login
# keychain of this Mac out of it. No prompt appears, no real key is involved and DuoLoom may
# keep running.
#
# Usage: scripts/test-keychain.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
dir="$(mktemp -d /private/tmp/duoloom-keychain.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/home/Library/Preferences"
keychain="$dir/test.keychain"
settings() { security default-keychain; security list-keychains; }
before="$(settings)"

for build in old new; do
  { cat scripts/keychain-check.swift; echo "nonisolated let buildName = \"$build\""; } > "$dir/$build.swift"
  swiftc -suppress-warnings -swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -parse-as-library -o "$dir/$build" "$dir/$build.swift" \
    DuoLoom/Service/{ServiceEndpoint,ServiceProfile,CredentialStore}.swift DuoLoom/Shared/String+Blank.swift
done

isolated() { HOME="$dir/home" "$@"; }
isolated security create-keychain -p test "$keychain"
isolated security list-keychains -s "$keychain"
isolated security default-keychain -s "$keychain"
isolated security unlock-keychain -p test "$keychain"

failed=0
check() { # title build expected steps…
  local title="$1" build="$2" expected="$3" result
  shift 3
  result="$(isolated "$dir/$build" "$keychain" "$@" | paste -sd ' ' -)"
  if [[ "$result" == "$expected" ]]; then echo "PASS  $title"; else
    echo "FAIL  $title"; echo "      expected: $expected"; echo "      got:      $result"; failed=1
  fi
}
id=00000000-0000-0000-0000-0000000000AA
check "one build saves, replaces and reads" old "saved saved two $id" save=one save=two read items
check "a locked keychain refuses the new key and keeps the old one" old "locked denied unlocked two $id" lock save=three unlock read items
check "another build cannot read the key without asking" new "denied" read
check "the attempt did not harm the key" old "two" read
check "another build, locked: the old key stays" new "locked denied unlocked $id" lock save=three unlock items
check "and is still readable for the build that stored it" old "two" read
check "another build replaces the key and reads its own" new "saved four $id" save=four read items
check "the earlier build does not get the new key without asking" old "denied" read
check "it can replace it again" old "saved five $id" save=five read items
check "another build deletes the key" new "deleted none" delete items

if [[ "$(settings)" == "$before" ]]; then echo "PASS  the keychain settings of this Mac are unchanged"; else
  echo "FAIL  the keychain settings of this Mac changed"; settings; failed=1
fi
exit $failed
