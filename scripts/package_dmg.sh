#!/bin/bash
# Package an existing DuoLoom application. Compatible with macOS Bash 3.2.
# No build, app modification, notarization or publication is performed.
set -euo pipefail
unset CDPATH

usage() {
  cat <<'HELP'
Usage:
  bash scripts/package_dmg.sh [--replace] "/path/to/DuoLoom.app"
  bash scripts/package_dmg.sh [--replace] --background-only

Full build: dist/DuoLoom-<CFBundleShortVersionString>.dmg and .dmg.sha256
Background only: dist/DuoLoom-background.tiff (1x and 2x)
Use --replace to overwrite existing output files.
Optional DMG_SIGN_IDENTITY: Developer ID Application name or certificate hash.
This signs only the DMG and requires an already Developer ID signed app.
A timestamp is requested when signing. Nothing is uploaded for notarization.
HELP
}
fail() { printf 'DuoLoom DMG | %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "Missing tool: $1"; }
background=no
replace=no
app=''
while [[ $# -gt 0 ]]; do
  case "$1" in
    --background-only) background=yes ;;
    --replace) replace=yes ;;
    -h|--help) usage; exit 0 ;;
    -*) fail "Unrecognized option: $1" ;;
    *) [[ -z "$app" && -n "$1" ]] || fail 'Supply exactly one app path.'
       app="$1" ;;
  esac
  shift
done
if [[ "$background" == yes ]]; then
  [[ -z "$app" ]] || fail 'Do not supply an app with --background-only.'
elif [[ -z "$app" ]]; then
  usage >&2
  exit 2
fi
[[ "$(uname -s)" == Darwin ]] || fail 'Run on macOS.'
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
assets="$root/packaging/dmg"
layout="$assets/finder_layout.py"
art="$assets/DuoLoom-background.png"
[[ -s "$layout" && -s "$art" ]] || fail 'Keep scripts/ and packaging/dmg/ together.'
for tool in sips tiffutil python3; do need "$tool"; done
layout_tool() { python3 -IB "$layout" "$@"; }
dimensions="$(layout_tool size)"
read -r width height <<< "$dimensions"
volume="$(layout_tool volume)"
[[ "$volume" == 'DuoLoom' ]] || fail 'Unexpected Finder layout.'
out="$root/dist"
[[ ! -L "$out" ]] || fail 'Use a real dist directory, not a symbolic link.'
identity="${DMG_SIGN_IDENTITY:-}"
check_output() {
  [[ ! -L "$1" ]] || fail "Refusing to replace symbolic link: $1"
  if [[ -e "$1" ]]; then
    [[ -f "$1" && "$replace" == yes ]] || fail "Output exists: $1 (use --replace for a regular file)."
  fi
}
if [[ "$background" == yes ]]; then
  check_output "$out/DuoLoom-background.tiff"
else
  for tool in hdiutil ditto plutil codesign shasum; do need "$tool"; done
  [[ -d "$app" ]] || fail "App not found: $app"
  app="$(cd "$app" && pwd -P)"
  [[ "$app" == */DuoLoom.app ]] || fail 'Expected DuoLoom.app.'
  [[ "$out" != "$app"/* ]] || fail 'The output directory cannot be inside the app.'
  plist="$app/Contents/Info.plist"
  [[ -s "$plist" && ! -L "$plist" ]] || fail 'Missing or invalid Contents/Info.plist.'
  version="$(plutil -extract CFBundleShortVersionString raw -o - "$plist")"
  bundle="$(plutil -extract CFBundleIdentifier raw -o - "$plist")"
  binary="$(plutil -extract CFBundleExecutable raw -o - "$plist")"
  [[ "$version" =~ ^[0-9]+([.][0-9]+){0,2}$ ]] || fail "Unexpected version: $version"
  [[ "$bundle" == io.github.hyperlambdax.duoloom ]] || fail "Wrong bundle identifier: $bundle"
  [[ -n "$binary" && "$binary" != */* && -f "$app/Contents/MacOS/$binary" && -x "$app/Contents/MacOS/$binary" ]] ||
    fail 'Missing or invalid application executable.'
  name="DuoLoom-$version.dmg"
  check_output "$out/$name"
  check_output "$out/$name.sha256"
  signed=no
  if details="$(codesign -dvv "$app" 2>&1)"; then
    codesign --verify --deep --strict --verbose=2 "$app"
    signed=yes
  elif [[ -z "$identity" ]]; then
    printf 'Warning: no readable app signature. This is a local layout test only.\n' >&2
  fi
  if [[ -n "$identity" ]]; then
    [[ "$signed" == yes && "$details" == *'Authority=Developer ID Application:'* ]] ||
      fail 'DMG signing requires a previously Developer ID Application signed app.'
    [[ "$identity" == 'Developer ID Application: '* || "$identity" =~ ^[[:xdigit:]]{40}$ ]] ||
      fail 'Set DMG_SIGN_IDENTITY to a Developer ID Application identity or certificate hash.'
  fi
fi

mkdir -p "$out"
work="$(mktemp -d "$out/.duoloom.XXXXXXXX")"
mount="$work/volume"
attached=no
detach_image() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if hdiutil detach "$mount" >/dev/null; then
      attached=no
      return 0
    fi
    sleep 2
  done
  return 1
}
cleanup() {
  local result=$?
  trap - EXIT INT TERM HUP
  if [[ "$attached" == yes ]] && ! detach_image; then
    printf 'Unmount manually: hdiutil detach %q\nKept %s\n' "$mount" "$work" >&2
    exit 1
  fi
  # Never traverse a potentially mounted volume. An interrupted attach leaves
  # the private image and directory intact until a human unmounts it.
  if [[ -e "$mount" ]] && ! rmdir "$mount"; then
    printf 'Kept working directory. Check mount: %q\n' "$mount" >&2
    exit 1
  fi
  rm -f "$work"/*.tiff "$work"/*.dmg "$work"/*.sha256
  rmdir "$work" || printf 'Kept remaining files in %s\n' "$work" >&2
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# Finder positions and both TIFF representations share one set of dimensions.
tiff="$work/DuoLoom-background.tiff"
for scale in 1 2; do
  dpi=$((72 * scale))
  rep="$work/back.tiff"
  if [[ "$scale" == 2 ]]; then rep="$work/back@2x.tiff"; fi
  sips -s format tiff -z "$((height * scale))" "$((width * scale))" \
    -s dpiWidth "$dpi" -s dpiHeight "$dpi" "$art" --out "$rep" >/dev/null
done
tiffutil -cathidpicheck "$work/back.tiff" "$work/back@2x.tiff" -out "$tiff"
[[ -s "$tiff" ]] || fail 'TIFF assembly failed.'
if [[ "$background" == yes ]]; then
  mv -f "$tiff" "$out/DuoLoom-background.tiff"
  printf '%s\n' "$out/DuoLoom-background.tiff"
  exit 0
fi

# Use private mount points, even when another DuoLoom image is open.
rw="$work/staging.dmg"
image="$work/$name"
size_kb="$(du -sk "$app" | awk '{print $1}')"
size_mb=$((size_kb * 2 / 1024 + 64))
hdiutil create -size "${size_mb}m" -volname "$volume" -fs HFS+ -type UDIF "$rw"
attach_image() {
  mkdir -p "$mount"
  hdiutil attach -nobrowse -noautoopen -mountpoint "$mount" "$1" "$2" >/dev/null
  attached=yes
  python3 -IB -c 'import os,sys; sys.exit(not os.path.ismount(sys.argv[1]))' "$mount" ||
    fail "Mount not found at $mount"
}
attach_image -readwrite "$rw"
ditto "$app" "$mount/DuoLoom.app"
ln -s /Applications "$mount/Applications"
cp "$tiff" "$mount/.background.tiff"
layout_tool write "$mount"
detach_image || fail 'Cannot detach staging image.'
hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -o "$image"

if [[ -n "$identity" ]]; then
  codesign --sign "$identity" --identifier "$bundle.dmg" --timestamp "$image"
  codesign --verify --strict "$image"
  image_details="$(codesign -dvv "$image" 2>&1)"
  [[ "$image_details" == *'Authority=Developer ID Application:'* ]] ||
    fail 'Expected a Developer ID Application signature on the DMG.'
fi

# Re-open the final image to check the actual payload and the Finder alias.
hdiutil verify "$image"
attach_image -readonly "$image"
[[ -L "$mount/Applications" && "$(readlink "$mount/Applications")" == /Applications ]] ||
  fail 'Invalid Applications link.'
cmp "$tiff" "$mount/.background.tiff"
cmp "$plist" "$mount/DuoLoom.app/Contents/Info.plist"
cmp "$app/Contents/MacOS/$binary" "$mount/DuoLoom.app/Contents/MacOS/$binary"
layout_tool verify "$mount"
if [[ "$signed" == yes ]]; then
  codesign --verify --deep --strict --verbose=2 "$mount/DuoLoom.app"
fi
detach_image || fail 'Cannot detach verification image.'
( cd "$work" && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256" )
mv -f "$image" "$out/$name"
mv -f "$image.sha256" "$out/$name.sha256"
printf '\n%s\n%s\n' "$out/$name" "$out/$name.sha256"
if [[ -z "$identity" ]]; then
  echo 'DMG is unsigned. Test locally.'
else
  echo 'DMG signed. Not submitted for notarization. Refresh SHA-256 after stapling.'
fi
