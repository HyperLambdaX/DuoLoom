#!/bin/bash
# Build the DuoLoom that is published: a Release signed with a Developer ID,
# notarized by Apple and packed into a disk image. macOS Bash 3.2.
#
#   scripts/release.sh                 # build, sign, notarize, package, check
#   scripts/release.sh --no-notarize   # a trial without Apple; nothing reaches dist/
#   scripts/release.sh --verify IMAGE  # check a finished disk image, such as a download
#
# Options: --replace overwrites the disk image of the same version in dist/,
# --allow-dirty builds with uncommitted changes (only with --no-notarize),
# --built-here goes with --verify on the Mac that built the image and also
# searches it for the names of this Mac.
#
# The project signs the app to run locally and stays that way. This script
# archives it as anyone can and replaces the signature of a copy:
#   1. a clean archive of the Release configuration, universal. An archive
#      is stripped and not instrumented. A plain build of the scheme measures
#      code coverage and keeps its symbols, and with them the paths of the
#      Mac that built it.
#   2. the Developer ID signature: hardened runtime, a secure timestamp and
#      the entitlements of DuoLoom/DuoLoom.entitlements, nothing else
#   3. Apple notarizes the app; its ticket is stapled
#   4. scripts/package_dmg.sh packs the app and signs the disk image
#   5. Apple notarizes the disk image; its ticket is stapled
#   6. the app inside the finished image is checked, then the image and its
#      checksum move to dist/. What is in dist/ has passed every check.
# The signed app and the packed image are searched for what must stay on
# this Mac before either is sent to Apple, and the image again at the end:
# its folders, the names of the account and of the Mac, the git address,
# the lines of the block list, keys and tokens (scripts/privacy-search.py).
# A find stops the run. The report names it and never shows it.
# Everything this script and the tools it runs print passes through a veil
# that leaves the same strings out, so that a log of a run can be shown to
# others: paths are relative to the repository, a name is "***".
# --verify gives the same answer on every Mac: it searches for keys and for
# the folders of any Mac. The names of the Mac that checks would turn up by
# chance. --built-here adds them and the block list, where the image was
# built.
# dist/ holds the two files of the version that is published and nothing
# else: no other version, no folder, nothing the Finder left. Upload the two
# files by name, never the folder. The debug symbols of the build go to
# symbols/. Keep them, a crash report of this build cannot be read without
# them, and never publish them: they name the folders of this Mac.
# The work is done in build/release/, which also keeps the logs. Only one
# build (including a trial) can run in a checkout at a time.
#
# It needs a "Developer ID Application" identity in the keychain. If there
# are several, name one by its SHA-1 hash in DUOLOOM_SIGN_IDENTITY. The
# notarization takes its credentials from the keychain profile
# "DuoLoom-notary" (or DUOLOOM_NOTARY_PROFILE), stored once with
#   xcrun notarytool store-credentials DuoLoom-notary --apple-id ADDRESS --team-id TEAM
# This script never sees them. It uploads to Apple's notary service only and
# publishes nothing.
set -euo pipefail
unset CDPATH
# What a caller exported for another repository, as a hook of git does,
# must not send git there.
for variable in $(git rev-parse --local-env-vars); do unset "$variable"; done
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
privacy="$root/scripts/privacy-search.py"
publisher="$root/scripts/release-output.py"
veil() { python3 -IB "$privacy" veil --any-mac --this-mac "$root"; }

# The script runs itself once more and veils all that the second run and
# its tools print. Sourced, as scripts/test-release.sh does, it does not.
if [[ "${BASH_SOURCE[0]}" == "$0" && "${DUOLOOM_RELEASE_OUTPUT:-}" != veiled ]]; then
  status=0
  DUOLOOM_RELEASE_OUTPUT=veiled "$BASH" "$0" "$@" 2>&1 | veil || status=$?
  exit "$status"
fi

fail() { printf 'release: %s\n' "$*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; }

notarize=yes
replace=no
allow_dirty=no
built_here=no
verify=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-notarize) notarize=no ;;
    --replace) replace=yes ;;
    --allow-dirty) allow_dirty=yes ;;
    --built-here) built_here=yes ;;
    --verify) [[ $# -ge 2 && -f "$2" ]] || fail '--verify needs a disk image'; verify="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done
[[ "$(uname -s)" == Darwin ]] || fail 'run on macOS'
[[ "$allow_dirty" == no || "$notarize" == no ]] || fail '--allow-dirty is for a trial: add --no-notarize'
[[ "$built_here" == no || -n "$verify" ]] || fail '--built-here goes with --verify'
# What this Mac builds is always searched for its own names.
[[ -n "$verify" ]] || built_here=yes
entitlements="$root/DuoLoom/DuoLoom.entitlements"
bundle_id=io.github.hyperlambdax.duoloom
profile="${DUOLOOM_NOTARY_PROFILE:-DuoLoom-notary}"

# A disk image is mounted at a private place and never left behind, nor is
# its unpacked copy.
volume=""
unpacked=""
detach_volume() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if quiet hdiutil detach "$volume"; then rmdir "$volume"; volume=""; return 0; fi
    sleep 2
  done
  printf 'Unmount manually: hdiutil detach %q\n' "$volume" >&2
  return 1
}
trap '[[ -z "$unpacked" ]] || rm -f "$unpacked"; [[ -z "$volume" ]] || detach_volume' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

field() { plutil -extract "$2" raw -o - "$1"; }
# Runs a command and shows what it printed only if it fails. hdiutil prints
# a deprecation warning on every call from macOS 27 on.
quiet() {
  local output
  output="$("$@" 2>&1)" || { printf '%s\n' "$output" >&2; return 1; }
}

# The entitlements in a signature must be those of the source file: no
# debugging entitlement, no exception, nothing more.
check_entitlements() {
  codesign -d --entitlements - --xml "$1" 2> /dev/null | python3 -IB -c '
import plistlib, sys
expected = plistlib.load(open(sys.argv[1], "rb"))
signed = sys.stdin.buffer.read()
actual = plistlib.loads(signed) if signed else {}
listed = ", ".join(f"{key}={value}" for key, value in sorted(actual.items())) or "none"
if actual != expected or "com.apple.security.get-task-allow" in actual:
    sys.exit("release: unexpected entitlements: " + listed)
print("Entitlements: " + listed)' "$entitlements"
}

# Gatekeeper's verdict on an app (execute) or a disk image (open).
check_gatekeeper() {  # path, type, further options of spctl
  local path="$1" verdict
  shift
  xcrun stapler validate -q "$path" || fail "no valid notarization ticket is stapled to $path"
  verdict="$(spctl --assess --verbose=2 --type "$@" "$path" 2>&1)" || fail "Gatekeeper rejects $path: $verdict"
  [[ "$verdict" == *'source=Notarized Developer ID'* ]] || fail "not notarized: $verdict"
  echo 'Gatekeeper:   accepted, Notarized Developer ID, ticket stapled'
}

# Searches files and folders for what must not be in anything published
# (scripts/privacy-search.py): what seems to be a key, a token or a private
# key, the folders that only a path of some Mac names and, for what this
# Mac built, its own folders, the names of its account and of the Mac
# itself, the git addresses and the lines of the block list. The strings
# in the Developer ID are skipped only for automatic matches. Explicit
# block list entries always apply on the build Mac.
check_privacy() {  # what is signed, then the files and folders
  local signer scope
  signer="$(codesign -dvv "$1" 2>&1 | sed -n 's/^Authority=Developer ID Application: //p' || true)"
  shift
  scope=(--any-mac --attributes)
  [[ "$built_here" == no ]] || scope+=(--this-mac "$root")
  python3 -IB "$privacy" search "--signer=$signer" "${scope[@]}" -- "$@" || exit 1
  [[ "$built_here" == yes ]] ||
    echo '              Not for the names of this Mac: --built-here adds them where the image was built'
}

# The checks of SPEC S03 on a signed app, for every architecture.
check_app() {  # app, notarized (yes or no)
  local app="$1" plist="$1/Contents/Info.plist" binary archs arch details flags
  binary="$app/Contents/MacOS/$(field "$plist" CFBundleExecutable)"
  [[ "$(field "$plist" CFBundleIdentifier)" == "$bundle_id" ]] || fail "wrong bundle identifier in $app"
  archs="$(lipo -archs "$binary")"
  [[ " $archs " == *' arm64 '* && " $archs " == *' x86_64 '* ]] || fail "not universal: $archs"
  # What a plain build of the scheme has and an archive has not. It also
  # keeps the paths of the Mac that built it, which check_privacy finds.
  [[ -z "$(otool -l "$binary" | grep 'sectname __llvm_')" ]] || fail "$app is instrumented for code coverage"
  codesign --verify --deep --strict "$app" || fail "the signature of $app is not valid"
  for arch in $archs; do
    details="$(codesign -dv --verbose=4 --architecture "$arch" "$app" 2>&1)"
    [[ "$details" == *"Identifier=$bundle_id"$'\n'* ]] || fail "wrong identifier in the signature ($arch)"
    [[ "$details" == *'Authority=Developer ID Application:'* ]] || fail "not signed with a Developer ID ($arch)"
    [[ "$details" == *$'\nTimestamp='* ]] || fail "no secure timestamp ($arch)"
    flags="$(printf '%s\n' "$details" | sed -n 's/^CodeDirectory .* flags=[^(]*(\([^)]*\)).*/\1/p')"
    [[ ",$flags," == *,runtime,* ]] || fail "no hardened runtime ($arch): flags=$flags"
  done
  echo "App:          DuoLoom $(field "$plist" CFBundleShortVersionString) ($(field "$plist" CFBundleVersion)), $archs, macOS $(field "$plist" LSMinimumSystemVersion) or later"
  echo "Signature:    valid, flags=$flags, team $(printf '%s\n' "$details" | sed -n 's/^TeamIdentifier=//p'), $(printf '%s\n' "$details" | sed -n 's/^Timestamp=//p')"
  echo "CDHash:       $(printf '%s\n' "$details" | sed -n 's/^CDHash=//p') ($arch)"
  check_entitlements "$app"
  [[ "$2" == no ]] || check_gatekeeper "$app" execute
}

# The checksum in the file beside an image must be that of this image. The
# file name written there is not used: a second download gets another name
# while the first one, which that name means, is still beside it.
check_checksum() {  # image
  local expected actual
  [[ -e "$1.sha256" ]] || return 0
  expected="$(awk 'NF { print tolower($1); exit }' "$1.sha256")" || fail "cannot read $(basename "$1").sha256"
  actual="$(shasum -a 256 "$1" | cut -d' ' -f1)"
  [[ "$expected" =~ ^[0-9a-f]{64}$ && "$expected" == "$actual" ]] ||
    fail "$(basename "$1") does not match its .sha256 file"
  echo 'Checksum:     matches the .sha256 file beside it'
}

# Checks a disk image and the app inside it.
check_image() {  # image, notarized (yes or no)
  local image="$1" dir parts
  quiet hdiutil verify "$image" || fail "damaged disk image: $(basename "$image")"
  codesign --verify --strict "$image" || fail "the signature of $(basename "$image") is not valid"
  [[ "$(codesign -dvv "$image" 2>&1)" == *'Authority=Developer ID Application:'* ]] ||
    fail "$(basename "$image") is not signed with a Developer ID"
  echo "Disk image:   $(basename "$image"), $(( $(stat -f %z "$image") / 1024 )) KB"
  echo "SHA-256:      $(shasum -a 256 "$image" | cut -d' ' -f1)"
  check_checksum "$image"
  [[ "$2" == no ]] || check_gatekeeper "$image" open --context context:primary-signature
  dir="$(mktemp -d "${TMPDIR:-/tmp}/duoloom-release.XXXXXXXX")"
  quiet hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$dir" "$image" ||
    { rmdir "$dir"; fail "cannot open $(basename "$image")"; }
  volume="$dir"
  [[ "$(readlink "$volume/Applications")" == /Applications ]] || fail 'no link to /Applications in the disk image'
  check_app "$volume/DuoLoom.app" "$2"
  # Every file of the image, not only the app, and the image without its
  # compression, which shows what the file system holds beside the files.
  unpacked="$dir.unpacked-image.cdr"
  quiet hdiutil convert "$image" -format UDTO -o "$unpacked" || fail "cannot unpack $(basename "$image")"
  parts=("$volume" "$unpacked")
  [[ ! -f "$image.sha256" ]] || parts+=("$image.sha256")
  check_privacy "$image" "${parts[@]}"
  rm -f "$unpacked"
  unpacked=""
  detach_volume
}

# Lock the checkout itself, outside the tree that prepare_work removes.
# flock belongs to the open file description: Bash keeps it on descriptor 9
# after Python exits, through publication and cleanup. No stale lock file.
lock_release() {
  exec 9< "$root" || fail 'cannot open the checkout for locking'
  python3 -IB -c '
import fcntl, sys
try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit("release: another release or trial is running in this checkout")
except OSError:
    sys.exit("release: cannot lock the checkout")' || exit 1
}

# Never clean a work tree reached through a link. The archive, logs and
# debug symbols belong to the user who runs the build.
prepare_work() {
  work="$root/build/release"
  [[ ! -L "$root/build" && ! -L "$work" ]] || fail 'build and build/release must not be links'
  mkdir -p "$root/build" || fail 'cannot create build/'
  # Clean relative to the directory we checked, even if build is moved.
  ( cd -P "$root/build" && [[ "$PWD" == "$root/build" ]] &&
    rm -rf release && mkdir -m 700 release ) || fail 'cannot prepare build/release'
}

# dist/ and symbols/ are two folders of their own, or not there yet, and
# no file that will be written there is a link. A link would send what is
# written to another place, such as the debug symbols into dist/.
check_output_folders() {  # the files that will be written
  local folder output
  for folder in dist symbols; do
    [[ ! -L "$root/$folder" ]] || fail "$folder is a link: it must be a folder of its own"
    [[ ! -e "$root/$folder" || -d "$root/$folder" ]] || fail "$folder is not a folder"
  done
  [[ ! "$root/dist" -ef "$root/symbols" ]] || fail 'dist and symbols are the same folder'
  for output in "$@"; do
    [[ ! -L "$root/$output" ]] || fail "$output is a link: move it away"
    [[ ! -e "$root/$output" ]] && continue
    [[ -f "$root/$output" && "$(stat -f %l "$root/$output")" == 1 ]] ||
      fail "$output must be a regular file without other links"
  done
}

# What dist/ holds besides the two files of a version. Nothing may: it
# could be uploaded with them. The names are veiled like all output.
dist_extras() {  # name of the disk image
  local dist="$root/dist"
  [[ -e "$dist" || -L "$dist" ]] || return 0
  [[ -d "$dist" && ! -L "$dist" ]] || fail 'dist is not a folder of its own'
  ( cd "$dist" && find . -mindepth 1 -maxdepth 1 \( ! -type f -o ! \( -name "$1" -o -name "$1.sha256" \) \) ) |
    sed 's|^\./|dist/|' | veil || fail 'cannot read dist/'
}

# Repeat all checks after notarization, including permission to replace
# files that may have appeared while we waited.
check_destinations() {  # image name
  local output extras
  local targets=("dist/$1" "dist/$1.sha256" "symbols/${1%.dmg}.dSYM.zip")
  check_output_folders "${targets[@]}"
  for output in "${targets[@]}"; do
    [[ ! -e "$root/$output" || "$replace" == yes || "$notarize" == no ]] ||
      fail "$output exists: move it away or pass --replace"
  done
  extras="$(dist_extras "$1")" || exit 1
  [[ -z "$extras" || "$notarize" == no ]] ||
    fail "dist/ is for the disk image and its checksum only. Move away:"$'\n'"$extras"
}

publish_outputs() {  # image, matching debug symbols
  local name="${1##*/}" archive
  archive="$work/${name%.dmg}.dSYM.zip"
  ditto -c -k --keepParent "$2" "$archive" || fail 'cannot archive the debug symbols'
  check_destinations "$name"
  python3 -IB "$publisher" "$root" "$1" "$archive" "$replace" || exit 1
}

# Sourced, as scripts/test-release.sh does, this file ends here: it defines
# the checks above and releases nothing.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

if [[ -n "$verify" ]]; then
  check_image "$verify" yes
  exit 0
fi

cd "$root"
lock_release
[[ -z "$(git status --porcelain)" || "$allow_dirty" == yes ]] ||
  fail 'commit your changes first: a release is the build of one commit'
identity="${DUOLOOM_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity="$(security find-identity -v -p codesigning | awk '/"Developer ID Application: / { print $2 }')"
  [[ -n "$identity" ]] || fail 'no "Developer ID Application" identity in the keychain'
  [[ "$identity" != *$'\n'* ]] || fail 'several Developer ID identities: name one in DUOLOOM_SIGN_IDENTITY'
fi
[[ "$identity" =~ ^[[:xdigit:]]{40}$ ]] ||
  fail 'DUOLOOM_SIGN_IDENTITY is the SHA-1 hash that "security find-identity -v -p codesigning" shows'
if [[ "$notarize" == yes ]]; then
  xcrun notarytool history --keychain-profile "$profile" > /dev/null 2>&1 ||
    fail "the keychain profile \"$profile\" gives no access to the notary service (see --help)"
fi

# Uploads a file to the notary service, waits for the answer and keeps the
# service's log. The submission is named first: it goes on at Apple even if
# the wait here is interrupted.
submit() {  # file, name for the logs
  local id status
  xcrun notarytool submit "$1" --keychain-profile "$profile" --output-format json > "$work/notary-$2.json"
  id="$(field "$work/notary-$2.json" id)"
  echo "Submission $id, waiting for Apple…"
  xcrun notarytool wait "$id" --keychain-profile "$profile" --output-format json > "$work/notary-$2.json" || true
  status="$(field "$work/notary-$2.json" status 2> /dev/null || echo unknown)"
  xcrun notarytool log "$id" --keychain-profile "$profile" "$work/notary-$2-log.json" > /dev/null 2>&1 || true
  [[ "$status" == Accepted ]] ||
    fail "Apple answered \"$status\" for $(basename "$1"), submission $id. See $work/notary-$2-log.json"
  echo "Accepted. Log: build/release/notary-$2-log.json"
}
# The ticket can take a moment to become available after the answer.
staple() {
  local attempt
  for attempt in 1 2 3 4 5 6; do
    if xcrun stapler staple -q "$1"; then return 0; fi
    sleep 10
  done
  fail "cannot staple the ticket to $1"
}

prepare_work
source_label="$(git log -1 --format='%h %s')"
[[ -z "$(git status --porcelain)" ]] || source_label="$source_label, with uncommitted changes"

step "Archive $source_label"
xcodebuild -project DuoLoom.xcodeproj -scheme DuoLoom -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$work/DerivedData" \
  -archivePath "$work/DuoLoom.xcarchive" archive > "$work/xcodebuild.log" 2>&1 ||
  { tail -n 30 "$work/xcodebuild.log" >&2; fail "the build failed: $work/xcodebuild.log"; }
built="$work/DuoLoom.xcarchive/Products/Applications/DuoLoom.app"
symbols="$work/DuoLoom.xcarchive/dSYMs/DuoLoom.app.dSYM"
# What is signed below is what the project asks for, so that the published
# app has the entitlements it was developed and tested with.
check_entitlements "$built"
app="$work/DuoLoom.app"
ditto "$built" "$app"
version="$(field "$app/Contents/Info.plist" CFBundleShortVersionString)"
[[ -n "$version" && "$version" != */* ]] || fail 'invalid release version'
name="DuoLoom-$version.dmg"
check_destinations "$name"
# Only the bundle is signed. Other code inside it would need its own
# signature first.
binary="$app/Contents/MacOS/$(field "$app/Contents/Info.plist" CFBundleExecutable)"
nested="$(find "$app" -type f ! -path "$binary" -exec sh -c 'lipo -archs "$1" > /dev/null 2>&1' _ {} \; -print)"
[[ -z "$nested" ]] || fail "more code than the main executable in the bundle:"$'\n'"$nested"
uuids() { dwarfdump --uuid "$1" | awk '{ print $2, $3 }' | sort; }
[[ -d "$symbols" && "$(uuids "$symbols")" == "$(uuids "$binary")" ]] ||
  fail "the debug symbols in $symbols are not those of this build"

step 'Sign with the Developer ID'
codesign --force --sign "$identity" --options runtime --timestamp --entitlements "$entitlements" "$app"
check_app "$app" no
check_privacy "$app" "$app"

if [[ "$notarize" == yes ]]; then
  step 'Notarize the app'
  ditto -c -k --keepParent "$app" "$work/DuoLoom.zip"
  submit "$work/DuoLoom.zip" app
  staple "$app"
fi

step 'Package the disk image'
# The packaging script writes to the dist/ beside it. A copy of it, with
# what it needs, writes below build/release/ and leaves the real dist/ alone.
mkdir -p "$work/package/scripts"
cp "$root/scripts/package_dmg.sh" "$work/package/scripts/"
cp -R "$root/packaging" "$work/package/"
DMG_SIGN_IDENTITY="$identity" bash "$work/package/scripts/package_dmg.sh" "$app" > "$work/package.log" 2>&1 ||
  { tail -n 30 "$work/package.log" >&2; fail "packaging failed: $work/package.log"; }
image="$work/package/dist/$name"
echo "Packed and signed $name"

step 'Check the disk image'
echo "Source:       $source_label"
check_image "$image" no
if [[ "$notarize" == no ]]; then
  printf '\nA trial, not notarized and not for publication:\n%s\n%s\n' "$app" "$image"
  exit 0
fi

step 'Notarize the disk image'
submit "$image" image
staple "$image"
# Stapling changed the image, so its checksum is made again.
( cd "$work/package/dist" && shasum -a 256 "$name" > "$name.sha256" )

step 'Check the finished disk image'
check_image "$image" yes
publish_outputs "$image" "$symbols"
printf '\nReady to publish, these two files and nothing else:\n%s\n%s\n' "dist/$name" "dist/$name.sha256"
printf 'Keep and never publish, the debug symbols:\n%s\n' "symbols/DuoLoom-$version.dSYM.zip"
