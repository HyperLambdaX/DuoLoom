#!/bin/bash
# Runs the tests that need a real connection or the real keychain (R10, P05):
# - HTTPS services on this Mac with good and bad certificates and redirects
#   (scripts/test-service.py). The test certificates are made for one run and are only
#   trusted by the test session; the trust settings of the Mac are not touched.
# - generic passwords in the login keychain, under a service name of their own, deleted
#   afterwards.
# No window is shown and the keyboard is not used. No real key is involved.
#
# Usage: scripts/test-network.sh [extra xcodebuild args…]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [[ "$(openssl x509 -help 2>&1)" != *-not_before* ]]; then
  echo "test-network: this openssl ($(openssl version 2>&1)) has no 'x509 -not_before', which the expired test certificate needs. Put OpenSSL 3.4 or later first in PATH, for example from Homebrew. The LibreSSL of macOS does not have it." >&2
  exit 1
fi
source scripts/test-host.sh
require_duoloom_host_stopped
dir="$(pwd)/build/network-tests"
rm -rf "$dir"
mkdir -p "$dir"

ca() { # name
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$dir/$1.key" -out "$dir/$1.pem" -days 30 \
    -subj "/CN=DuoLoom test $1" -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign 2>/dev/null
}
certificate() { # name issuer host [validity args…]
  local name="$1" issuer="$2" host="$3"
  shift 3
  openssl req -newkey rsa:2048 -nodes -keyout "$dir/$name.key" -out "$dir/$name.csr" -subj "/CN=$host" 2>/dev/null
  openssl x509 -req -in "$dir/$name.csr" -CA "$dir/$issuer.pem" -CAkey "$dir/$issuer.key" -out "$dir/$name.pem" "$@" \
    -extfile <(printf 'subjectAltName=DNS:%s,IP:127.0.0.1\nextendedKeyUsage=serverAuth\n' "$host") 2>/dev/null
}
ca root
ca stranger
certificate good root localhost -days 20
certificate expired root localhost -not_before 20260101000000Z -not_after 20260201000000Z
openssl req -newkey rsa:2048 -nodes -keyout "$dir/wronghost.key" -out "$dir/wronghost.csr" -subj "/CN=other.example" 2>/dev/null
openssl x509 -req -in "$dir/wronghost.csr" -CA "$dir/root.pem" -CAkey "$dir/root.key" -out "$dir/wronghost.pem" -days 20 \
  -extfile <(printf 'subjectAltName=DNS:other.example\nextendedKeyUsage=serverAuth\n') 2>/dev/null
certificate unknown stranger localhost -days 20
openssl x509 -in "$dir/root.pem" -outform der -out "$dir/root.der"

# Open both ends before starting Python so a failed launch cannot leave the
# shell blocked opening a writer. Only the parent keeps the writer.
mkfifo "$dir/stdin"
exec 3<>"$dir/stdin"
python3 scripts/test-service.py "$dir" <"$dir/stdin" 3>&- >"$dir/ports.json" &
server=$!
stop_server() {
  exec 3>&-  # EOF lets a healthy server exit by itself.
  rm -f "$dir/stdin"
  [[ -n "$server" ]] || return 0
  local attempts=0
  while kill -0 "$server" 2>/dev/null; do
    if (( attempts == 10 )); then
      kill -KILL "$server" 2>/dev/null || true
      break
    fi
    attempts=$((attempts + 1))
    sleep 0.1
  done
  wait "$server" 2>/dev/null || true
}
trap stop_server EXIT

# ServiceNetworkTests uses each listener by name. Validate the entire file
# it will read, including duplicate names that a normal JSON load discards.
validate_ports() {
  python3 -IB - "$dir/ports.json" 3>&- <<'PY'
import json
import sys

def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError
    return result

listeners = {"trusted", "other", "expired", "wrongHost", "unknownIssuer", "plain"}
try:
    with open(sys.argv[1], encoding="utf-8") as stream:
        ports = json.load(stream, object_pairs_hook=unique_object)
    if (not isinstance(ports, dict) or ports.keys() != listeners
            or not all(type(port) is int and 1 <= port <= 65535 for port in ports.values())
            or len(set(ports.values())) != len(listeners)):
        raise ValueError
except (OSError, ValueError, RecursionError):
    sys.exit("test-network: invalid ports.json from test-service.py (expected six distinct listener ports)")
PY
}

# Python prints one complete line after all listeners have started.
deadline=$((SECONDS + 10))
while true; do
  if ! kill -0 "$server" 2>/dev/null; then
    status=0
    wait "$server" || status=$?
    server=""
    echo "test-network: test-service.py exited during startup (status $status)" >&2
    exit 1
  fi
  if [[ -s "$dir/ports.json" ]] && IFS= read -r ports < "$dir/ports.json"; then
    validate_ports
    if kill -0 "$server" 2>/dev/null; then break; fi
    continue  # Report a server exit during validation above.
  fi
  if (( SECONDS >= deadline )); then
    echo 'test-network: test-service.py did not write ports.json within 10 seconds' >&2
    exit 1
  fi
  sleep 0.1
done

export TEST_RUNNER_DUOLOOM_NETWORK_TESTS="$dir"
require_duoloom_host_stopped
scripts/dev-build.sh test -only-testing:DuoLoomTests/ServiceNetworkTests -only-testing:DuoLoomTests/KeychainTests "$@" 3>&-
