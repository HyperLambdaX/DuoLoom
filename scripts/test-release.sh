#!/bin/bash
# Tests the checks of scripts/release.sh that need no build, and
# scripts/privacy-search.py with them: the search for what must not be
# published, the block list, the veil over the output, the checksum and the
# rules for dist/ and symbols/. It plants made-up keys and the names of this
# Mac in a scratch folder and removes it at the end. No build, no
# signature, no network and no keyboard focus. macOS Bash 3.2.
#
#   scripts/test-release.sh
#
# Run it after every change of scripts/release.sh or
# scripts/privacy-search.py.
set -uo pipefail
scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# What a caller exported for another repository, as a hook of git does,
# must not send git there: this test writes git settings.
for variable in $(git rev-parse --local-env-vars); do unset "$variable"; done
scratch="$(mktemp -d "${TMPDIR:-/tmp}/duoloom-test-release.XXXXXXXX")" || exit 1
scratch="$(cd "$scratch" && pwd -P)" || exit 1
[[ -d "$scratch" ]] || exit 1

# The search reads the home folder, the git settings and the repository of
# this Mac. Here they are made up, so that a run neither depends on the real
# ones nor shows them.
# The scratch folder is the temporary folder: the output names it so.
export HOME="$scratch/home" GIT_CONFIG_GLOBAL="$scratch/home/.gitconfig" GIT_CONFIG_NOSYSTEM=1 TMPDIR="$scratch"
unset DUOLOOM_PUBLIC_BLOCKLIST DUOLOOM_RELEASE_OUTPUT XDG_CONFIG_HOME
# Sourced, and without arguments, release.sh only defines its checks.
set --
source "$scripts/release.sh"
set +e
trap 'chmod -R u+rwx "$scratch" 2> /dev/null; rm -rf "$scratch"' EXIT
root="$scratch/repository"
mkdir -p "$HOME" "$root"
git init -q "$root"
if [[ "$(git -C "$root" rev-parse --absolute-git-dir)" != "$root/.git" ]]; then
  echo 'git does not work in the scratch repository: nothing was written' >&2
  exit 1
fi
global_address='somebody.global@example.invalid'
local_address='somebody.local@example.invalid'
git config --global user.email "$global_address"
git -C "$root" config user.email "$local_address"
built_here=yes

# Made up, and put together here: this file holds nothing that a search for
# secrets would report.
alphabet='aB3dE6gH9jK2mN5pQ8sT1vW4yZ7'
small='qwertyuiopasdfghjklzxcvbnm'
words='abcde_fghij_klmno_pqrst_uvwxy_'
hex='0123456789abcdef'
dashes='-----'
legacy_key="sk-$alphabet${alphabet:0:21}"
project_key="sk-proj-${alphabet}_$alphabet-$alphabet"
hex_key="sk-$hex$hex"
small_key="sk-$small${small:0:22}"
words_key="sk-$words${words:0:18}"
classic_token="ghp_$alphabet${alphabet:0:9}"
fine_token="github_pat_${alphabet:0:22}_$alphabet$alphabet${alphabet:0:5}"
pkcs8_key="${dashes}BEGIN PRIVATE KEY$dashes"
rsa_key="${dashes}BEGIN RSA PRIVATE KEY$dashes"
ssh_key="${dashes}BEGIN OPENSSH PRIVATE KEY$dashes"
blocked='Zanzibar-Quokka-77'

passed=0
failed=0
report=""
# What no report may show. The names of this Mac are added below.
planted=("$legacy_key" "$project_key" "$hex_key" "$small_key" "$words_key" "$classic_token" "$fine_token"
  "$global_address" "$local_address" "$blocked")

verdict() {  # name of the case, what is wrong with it or nothing
  if [[ -z "$2" ]]; then passed=$((passed + 1)); return; fi
  failed=$((failed + 1))
  printf 'FAIL  %s: %s\n' "$1" "$2"
}
shows_planted() {  # a text
  local text
  shopt -s nocasematch
  for text in "${planted[@]}"; do
    if [[ "$1" == *"$text"* ]]; then shopt -u nocasematch; return 0; fi
  done
  shopt -u nocasematch
  return 1
}
# judge NAME WANTED STATUS: the report of a search must hold WANTED, or the
# search must have passed if WANTED is empty. It must never show what it
# found.
judge() {
  local problem=""
  if [[ -z "$2" ]]; then
    [[ $3 -eq 0 ]] || problem='it stopped'
  elif [[ $3 -eq 0 ]]; then
    problem='it found nothing'
  elif [[ "$report" != *"$2"* ]]; then
    problem="it did not report \"$2\""
  fi
  if shows_planted "$report"; then
    problem='the report shows what it found'
  elif [[ -n "$problem" ]]; then
    printf '%s\n' "$report" | sed 's/^/      /'
  fi
  verdict "$1" "$problem"
}
expect() {  # NAME WANTED PATH…: as release.sh searches an app or an image
  local name="$1" wanted="$2" status=0
  shift 2
  report="$(check_privacy '' "$@" 2>&1)" || status=$?
  judge "$name" "$wanted" "$status"
}
expect_source() {  # NAME WANTED PATH…: as a tree of source files is searched
  local name="$1" wanted="$2" status=0
  shift 2
  report="$(python3 -IB "$privacy" search --this-mac "$root" -- "$@" 2>&1)" || status=$?
  judge "$name" "$wanted" "$status"
}
# Writes a text in an encoding, between other bytes:
# plant FILE ENCODING TEXT [what stands right before it]
plant() {
  mkdir -p "$(dirname "$1")"
  python3 -IB -c '
import sys
path, code, text, before = sys.argv[1:5]
open(path, "wb").write(b"\x01\x02\xff" + (before + text + "\n").encode(code) + b"\x03")' "$1" "$2" "$3" "${4- }"
}
cases=0
folder=""
next_folder() { cases=$((cases + 1)); folder="$scratch/case-$cases"; mkdir "$folder"; }

# Nothing to find: words that only look like the start of a key, a
# certificate, a public key, a link, gzip, UTF-16 and property lists.
clean="$scratch/clean"
mkdir -p "$clean/Sub folder"
{
  echo 'An ordinary task-list-item-checkbox-wrapper and a disk-image-of-the-next-release.'
  echo 'sk-short ghp_short github_pat_short risk-free'
  echo "${dashes}BEGIN CERTIFICATE$dashes"
  echo "${dashes}BEGIN PUBLIC KEY$dashes"
} > "$clean/notes.txt"
plant "$clean/Sub folder/wide.bin" utf-16-le 'A task-list-item-checkbox-wrapper in two bytes a letter.'
# Two strings of a program, each ended by a zero byte: no key begins here.
printf 'a mask\0-bottom-of-Window-Number2-of-the-screen\0' > "$clean/Sub folder/strings.bin"
gzip -c "$clean/notes.txt" > "$clean/Sub folder/notes.gz"
: > "$clean/Sub folder/empty"
ln -s /Applications "$clean/Applications"
python3 -IB -c '
import plistlib, sys
values = {"Name": "An ordinary task-list-item-checkbox-wrapper", "Kind": "desk-lamp-with-a-long-description-of-things",
          "Count": 3, "Data": b"\x00\x01\x02", "List": ["one", {"two": 2.5}]}
for name, form in (("binary", plistlib.FMT_BINARY), ("xml", plistlib.FMT_XML)):
    with open(f"{sys.argv[1]}/{name}.plist", "wb") as file:
        plistlib.dump(values, file, fmt=form)' "$clean/Sub folder"
expect 'a folder with nothing to find' '' "$clean"
expect 'a file with nothing to find' '' "$clean/notes.txt"

# Keys, tokens and private keys: in every encoding, at the start of a word
# and right after a letter.
for secret in legacy_key project_key hex_key small_key classic_token fine_token pkcs8_key rsa_key ssh_key; do
  case "$secret" in
    *_token) kind='a GitHub token' ;;
    pkcs8_key|rsa_key|ssh_key) kind='a private key' ;;
    *) kind='an API key' ;;
  esac
  for code in utf-8 utf-16-le utf-16-be utf-32-le utf-32-be; do
    for before in ' ' x; do
      next_folder
      plant "$folder/notes.bin" "$code" "${!secret}" "$before"
      expect "$secret as $code after \"$before\"" "$kind" "$folder"
    done
  done
done
next_folder
printf 'see %s\n' "$legacy_key" | gzip > "$folder/notes.gz"
expect 'a key inside gzip' 'an API key' "$folder"
next_folder
: > "$folder/$legacy_key.txt"
expect 'a key in the name of a file' 'an API key' "$folder"
next_folder
plant "$folder/notes.bin" utf-8 "$classic_token"
expect 'a token in a file that is searched by itself' 'a GitHub token' "$folder/notes.bin"

# A binary property list writes the length of a string as the byte before
# it. No length may hide a key, whatever the key is made of: the list is
# read as one, and found as bytes inside another file.
for filler in "$alphabet" "$words"; do
  for wrapping in 'a file' 'bytes inside another file'; do
    for first in $(seq 23 16 255); do
      next_folder
      count="$(python3 -IB -c '
import plistlib, sys
folder, first, filler, inside = sys.argv[1], int(sys.argv[2]), sys.argv[3] * 10, sys.argv[4] != "a file"
lengths = range(first, min(first + 16, 256))
for length in lengths:
    data = plistlib.dumps({"Key": "sk-" + filler[:length - 3]}, fmt=plistlib.FMT_BINARY)
    with open(f"{folder}/length-{length}.bin", "wb") as file:
        file.write(b"\x00\x01kept\x02" + data if inside else data)
print(len(lengths))' "$folder" "$first" "$filler" "$wrapping")"
      expect "keys of $count lengths from $first in a property list, ${filler:0:5}…, as $wrapping" 'an API key' "$folder"
      [[ "$(printf '%s\n' "$report" | grep -c 'length-[0-9]*\.bin: an API key')" == "$count" ]]
      verdict "each of the $count lengths from $first is reported, ${filler:0:5}…, as $wrapping" \
        "$([[ $? -eq 0 ]] || echo 'some were missed')"
    done
  done
done
next_folder
python3 -IB -c '
import plistlib, sys
key = sys.argv[2].encode()
inner = plistlib.dumps({"Token": sys.argv[2]}, fmt=plistlib.FMT_BINARY)
plistlib.dump({"Data": key}, open(sys.argv[1] + "/data.plist", "wb"), fmt=plistlib.FMT_XML)
plistlib.dump({"Archive": inner}, open(sys.argv[1] + "/nested.plist", "wb"), fmt=plistlib.FMT_XML)' "$folder" "$words_key"
expect 'a key as data of a property list, which XML writes in Base64' 'data.plist: an API key' "$folder"
verdict 'a key in a property list inside a property list' \
  "$([[ "$report" == *'nested.plist: an API key'* ]] || echo 'it was missed')"

# The strings of this Mac, in each spelling. One that is not set, or
# shorter than 5 characters, is not searched for.
spellings() {  # name of the case, what the report says, the string
  local code
  if [[ ${#3} -lt 5 ]]; then
    echo "SKIP  $1: not set on this Mac, or shorter than 5 characters"
    return
  fi
  planted+=("$3")
  for code in utf-8 utf-16-le utf-16-be utf-32-le utf-32-be; do
    next_folder
    plant "$folder/notes.bin" "$code" "$3"
    expect "$1 as $code" "$2" "$folder"
  done
  next_folder
  plant "$folder/notes.bin" utf-8 "$(printf '%s' "$3" | tr '[:lower:]' '[:upper:]')"
  expect "$1 in capitals" "$2" "$folder"
}
spellings 'the name of the account' 'name of this account' "$(id -un)"
spellings 'the full name of the account' 'name of this account' "$(id -F 2> /dev/null || true)"
spellings 'the name of the Mac' 'name of this Mac' "$(scutil --get ComputerName 2> /dev/null || true)"
spellings 'the network name of the Mac' 'name of this Mac' "$(scutil --get LocalHostName 2> /dev/null || true)"
spellings 'the git address of the Mac' 'the git address of this Mac' "$global_address"
spellings 'the git address of the repository' 'the git address of this repository' "$local_address"
spellings 'the home folder' 'the home folder of this account' "$HOME/Library/Preferences"
spellings 'the folder of the repository' 'the folder of this repository' "$root/build/release"
spellings 'a folder of some account' 'a folder of an account' '/Users/somebody/Documents'
spellings 'a temporary folder' 'a temporary folder of a Mac' '/var/folders/zz/made_up/T'
next_folder
: > "$folder/Notes of $local_address.txt"
expect 'a string in the name of a file' 'the git address of this repository' "$folder"
next_folder
mkdir "$folder/$global_address"
echo text > "$folder/$global_address/notes.txt"
expect 'a string in the name of a folder' 'the git address of this Mac' "$folder"
next_folder
ln -s "$HOME/Library/Fonts" "$folder/Fonts"
expect 'a string in the target of a link' 'the home folder of this account' "$folder"
next_folder
printf 'by %s\n' "$local_address" | gzip > "$folder/notes.gz"
expect 'a string inside gzip' 'the git address of this repository' "$folder"

# What cannot be looked at stops the search too, and no message shows a
# name that holds what is searched for.
next_folder
echo text > "$folder/notes.txt"
xattr -w com.example.where-from 'made up' "$folder/notes.txt"
expect 'an extended attribute' 'the extended attribute com.example.where-from' "$folder"
next_folder
echo text > "$folder/Notes of $local_address.txt"
xattr -w com.example.where-from 'made up' "$folder/Notes of $local_address.txt"
expect 'an extended attribute of a file with a string in its name' 'the extended attribute' "$folder"
expect 'a file that is not there' 'a file that cannot be read' "$scratch/no such file"
if [[ "$(id -u)" == 0 ]]; then
  echo 'SKIP  files and folders that cannot be read: root reads them all'
else
  next_folder
  echo text > "$folder/Notes of $local_address.txt"
  chmod 000 "$folder/Notes of $local_address.txt"
  expect 'a file that cannot be read, with a string in its name' 'a file that cannot be read' "$folder"
  next_folder
  mkdir "$folder/Folder of $local_address"
  echo text > "$folder/Folder of $local_address/notes.txt"
  chmod 000 "$folder/Folder of $local_address"
  expect 'a folder that cannot be read, with a string in its name' 'a folder that cannot be read' "$folder"
  chmod 700 "$folder/Folder of $local_address"
fi

# The block list: a line is found and named by its number, in every form
# that an editor saves. A list that is named or present and cannot be read
# stops the run.
list="$scratch/block-list.txt"
printf 'A first made-up line\n  %s  \nabc\n' "$blocked" > "$list"
next_folder
plant "$folder/notes.bin" utf-16-be "$(printf '%s' "$blocked" | tr '[:upper:]' '[:lower:]')"
DUOLOOM_PUBLIC_BLOCKLIST="$list" expect 'a line of the named block list' 'line 2 of the block list' "$folder"
DUOLOOM_PUBLIC_BLOCKLIST="$list" expect 'a block list that finds nothing' '' "$clean"
[[ "$report" == *'shorter than 5 characters: line 3 of the block list'* ]]
verdict 'a line too short to search for is told' "$([[ $? -eq 0 ]] || echo 'the report does not say so')"
expect 'no block list at the usual place' '' "$folder" 2> /dev/null
verdict 'without a block list the line is not found' "$([[ "$report" == *nothing* ]] || echo 'it was')"
forms="$scratch/forms"
mkdir "$forms"
printf 'A first line\r\n%s\r\n' "$blocked" > "$forms/CRLF"
printf 'A first line\r%s\r' "$blocked" > "$forms/CR"
printf '\xef\xbb\xbfA first line\n%s' "$blocked" > "$forms/UTF-8 with a byte-order mark"
{ printf '\xff\xfe'; printf 'A first line\n%s\n' "$blocked" | iconv -f UTF-8 -t UTF-16LE; } > "$forms/UTF-16 LE"
{ printf '\xfe\xff'; printf 'A first line\r\n%s\r\n' "$blocked" | iconv -f UTF-8 -t UTF-16BE; } > "$forms/UTF-16 BE"
for form in "$forms"/*; do
  DUOLOOM_PUBLIC_BLOCKLIST="$form" expect "a block list in ${form##*/}" 'line 2 of the block list' "$folder"
done
printf '\xef\xbb\xbf%s\n' "$blocked" > "$scratch/first-line.txt"
DUOLOOM_PUBLIC_BLOCKLIST="$scratch/first-line.txt" expect 'the first line after a byte-order mark' \
  'line 1 of the block list' "$folder"
printf '%s\n' "$blocked" | iconv -f UTF-8 -t UTF-16LE > "$scratch/no-mark.txt"
DUOLOOM_PUBLIC_BLOCKLIST="$scratch/no-mark.txt" expect 'a block list in UTF-16 without a byte-order mark' \
  'cannot read the block list' "$clean"
printf '\xd6\xd0\xce\xc4\n%s\n' "$blocked" > "$scratch/other-code.txt"
DUOLOOM_PUBLIC_BLOCKLIST="$scratch/other-code.txt" expect 'a block list in an encoding that is not Unicode' \
  'cannot read the block list' "$clean"
DUOLOOM_PUBLIC_BLOCKLIST="$scratch/no-such-list.txt" expect 'a named block list that is not there' \
  'cannot read the block list' "$clean"
DUOLOOM_PUBLIC_BLOCKLIST="$scratch" expect 'a named block list that is a folder' \
  'cannot read the block list' "$clean"
cp "$list" "$scratch/locked-list.txt"
chmod 000 "$scratch/locked-list.txt"
DUOLOOM_PUBLIC_BLOCKLIST="$scratch/locked-list.txt" expect 'a named block list that cannot be read' \
  'cannot read the block list' "$clean"
mkdir -p "$HOME/.config/duoloom"
usual="$HOME/.config/duoloom/public-blocklist.txt"
cp "$list" "$usual"
expect 'a line of the block list at the usual place' 'line 2 of the block list' "$folder"
chmod 000 "$usual"
expect 'a block list at the usual place that cannot be read' 'cannot read the block list' "$clean"
rm -f "$usual"
ln -s "$scratch/no-such-list.txt" "$usual"
expect 'a block list at the usual place that is a broken link' 'cannot read the block list' "$clean"
rm -f "$usual"

# An image from somewhere else, as --verify checks it without --built-here:
# keys and the folders of any Mac, not the strings of the Mac that checks.
built_here=no
next_folder
plant "$folder/notes.bin" utf-8 "$local_address and $blocked"
DUOLOOM_PUBLIC_BLOCKLIST="$list" expect 'for anyone: no string of this Mac, no block list' '' "$folder"
DUOLOOM_PUBLIC_BLOCKLIST="$scratch/no-such-list.txt" expect 'for anyone: the block list is not read' '' "$clean"
next_folder
plant "$folder/notes.bin" utf-16-le '/Users/somebody/Library'
expect 'for anyone: a folder of some account' 'a folder of an account' "$folder"
next_folder
plant "$folder/notes.bin" utf-16-le "$project_key" x
expect 'for anyone: a key' 'an API key' "$folder"
built_here=yes

# Source files, as they are searched before they are published: the
# strings of this Mac and keys. They may name the folders of any Mac, and
# git keeps no extended attributes.
next_folder
echo 'Look in /Users/somebody/Library or in /var/folders/.' > "$folder/notes.txt"
xattr -w com.example.where-from 'made up' "$folder/notes.txt"
expect_source 'source files: the folders of any Mac' '' "$folder"
echo "by $local_address" >> "$folder/notes.txt"
expect_source 'source files: a string of this Mac' 'the git address of this repository' "$folder"
next_folder
echo "key = $words_key" > "$folder/notes.txt"
expect_source 'source files: a key' 'an API key' "$folder"

# The veil over all that release.sh prints: paths become short forms, the
# strings of this Mac and what seems a secret become "***".
veiled="$(printf '%s\n' "log: $root/build/release/xcodebuild.log" "home: $HOME/Library/Keychains" \
  "by $local_address" "key $legacy_key" "about $blocked" 'An ordinary line.' |
  DUOLOOM_PUBLIC_BLOCKLIST="$list" veil)"
verdict 'the veil over lines of output' "$([[ "$veiled" == 'log: build/release/xcodebuild.log
home: ~/Library/Keychains
by ***
key ***
about ***
An ordinary line.' ]] || echo 'the lines are not as expected')"
# A real run of the script, which stops at a file that is no disk image.
image="$scratch/Image of $global_address.dmg"
echo 'no disk image' > "$image"
run="$("$scripts/release.sh" --verify "$image" 2>&1)"
status=$?
verdict 'a run that fails ends with status 1' "$([[ $status -eq 1 ]] || echo "it ended with $status")"
verdict 'a run names what it stopped at' "$([[ "$run" == *'damaged disk image: Image of ***.dmg'* ]] || echo 'it does not')"
verdict 'a run does not show the folders of this Mac' \
  "$([[ "$run" != *"$scratch"* && "$run" != *"${scratch#/private}"* ]] && ! shows_planted "$run" || echo 'it does')"

# The checksum beside an image is compared with this image, whatever name
# the file gives: beside a second download the first one is still there.
downloads="$scratch/downloads"
mkdir "$downloads"
first="$downloads/DuoLoom-9.9.9.dmg"
second="$downloads/DuoLoom-9.9.9 (1).dmg"
echo 'the first download' > "$first"
echo 'the second download' > "$second"
checksum_of() { shasum -a 256 "$1" | cut -d' ' -f1; }
checksum_case() {  # name of the case, passes or stops, image
  local got=passes
  ( check_checksum "$3" ) > /dev/null 2>&1 || got=stops
  verdict "$1" "$([[ "$got" == "$2" ]] || echo "it $got")"
}
checksum_case 'an image without a checksum beside it' passes "$first"
printf '%s  DuoLoom-9.9.9.dmg\n' "$(checksum_of "$first")" > "$first.sha256"
checksum_case 'an image with its checksum' passes "$first"
cp "$first.sha256" "$second.sha256"
checksum_case 'a second download beside the checksum of the first' stops "$second"
printf '%s  DuoLoom-9.9.9.dmg\n' "$(checksum_of "$second")" > "$second.sha256"
checksum_case 'a second download with its checksum under the first name' passes "$second"
printf '%s  DuoLoom-9.9.9.dmg\n' "$(checksum_of "$first" | tr '[:lower:]' '[:upper:]')" > "$first.sha256"
checksum_case 'a checksum in capitals' passes "$first"
echo 'no checksum' > "$first.sha256"
checksum_case 'a file beside the image that holds no checksum' stops "$first"
: > "$first.sha256"
checksum_case 'an empty file beside the image' stops "$first"

# dist/ may hold the two files of the version and nothing else.
image=DuoLoom-9.9.9.dmg
dist="$root/dist"
dist_case() {  # name of the case, the names that must be listed or "refused"
  local listed got status=0
  listed="$(dist_extras "$image" 2> /dev/null)" || status=$?
  got="$(printf '%s\n' "$listed" | sed 's|.*/||' | sort | tr '\n' ' ' | sed 's/ *$//')"
  [[ $status -eq 0 ]] || got=refused
  verdict "$1" "$([[ "$got" == "$2" ]] || echo "got \"$got\", not \"$2\"")"
}
dist_case 'no dist/' ''
mkdir "$dist"
dist_case 'an empty dist/' ''
touch "$dist/$image" "$dist/$image.sha256"
dist_case 'the two files of the version' ''
touch "$dist/.DS_Store"
dist_case 'a file that the Finder left' '.DS_Store'
rm "$dist/.DS_Store"
touch "$dist/DuoLoom-9.9.8.dmg" "$dist/DuoLoom-9.9.8.dmg.sha256"
dist_case 'the files of another version' 'DuoLoom-9.9.8.dmg DuoLoom-9.9.8.dmg.sha256'
rm "$dist"/DuoLoom-9.9.8.*
touch "$dist/Notes of $local_address.txt"
dist_case 'a file with a string of this Mac in its name' 'Notes of ***.txt'
rm "$dist/Notes of $local_address.txt"
mkdir -p "$dist/symbols/deeper"
dist_case 'a folder' 'symbols'
rm -r "$dist/symbols" "$dist/$image"
mkdir "$dist/$image"
dist_case 'a folder with the name of the disk image' "$image"
rmdir "$dist/$image"
ln -s "$scratch/elsewhere.dmg" "$dist/$image"
dist_case 'a link with the name of the disk image' "$image"
rm -r "$dist"
touch "$dist"
dist_case 'dist is a file' refused
rm "$dist"
mkdir "$scratch/elsewhere"
ln -s "$scratch/elsewhere" "$dist"
dist_case 'dist is a link to a folder' refused
rm "$dist"

# dist/ and symbols/ are folders of their own before anything is written.
folders_case() {  # name of the case, passes or stops
  local got=passes
  ( check_output_folders "dist/$image" "symbols/DuoLoom-9.9.9.dSYM.zip" ) > /dev/null 2>&1 || got=stops
  verdict "$1" "$([[ "$got" == "$2" ]] || echo "it $got")"
}
folders_case 'neither dist/ nor symbols/ yet' passes
mkdir "$root/dist" "$root/symbols"
folders_case 'two folders' passes
touch "$root/dist/$image" "$root/symbols/DuoLoom-9.9.9.dSYM.zip"
folders_case 'two folders with the files of an earlier run' passes
rm "$root/dist/$image" "$root/symbols/DuoLoom-9.9.9.dSYM.zip"
ln -s "../dist/DuoLoom-9.9.9.dSYM.zip" "$root/symbols/DuoLoom-9.9.9.dSYM.zip"
folders_case 'the file of the debug symbols is a link into dist/' stops
rm "$root/symbols/DuoLoom-9.9.9.dSYM.zip"
rmdir "$root/symbols"
ln -s dist "$root/symbols"
folders_case 'symbols is a link to dist/' stops
rm "$root/symbols"
touch "$root/symbols"
folders_case 'symbols is a file' stops
rm "$root/symbols"
rmdir "$root/dist"
ln -s "$scratch/elsewhere" "$root/dist"
folders_case 'dist is a link' stops
rm "$root/dist"

printf '%d passed, %d failed\n' "$passed" "$failed"
[[ $failed -eq 0 ]]
