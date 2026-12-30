#!/usr/bin/env python3
"""Search files for what must stay on the Mac that made them, or veil it.

    privacy-search.py search [--any-mac] [--this-mac ROOT] [--attributes]
                             [--signer NAME] PATH…
    privacy-search.py veil [--any-mac] [--this-mac ROOT]

search looks into files and folders: in the content, also inside gzip,
JSON and property lists, in the names and in the targets of links, in UTF-8, UTF-16
and UTF-32 alike and in any case. It always looks for what seems to be an
API key, a GitHub token or a private key.
  --any-mac     also the folders that only a path of some Mac names
  --this-mac    also the strings of this Mac: its home folder, ROOT (the
                repository), the names of the account and of the Mac, the
                git addresses and the lines of the block list
                (DUOLOOM_PUBLIC_BLOCKLIST, default
                ~/.config/duoloom/public-blocklist.txt)
  --attributes  also the extended attributes of the folders, which a disk
                image keeps: only the provenance mark of macOS may be there
  --signer      the name of a Developer ID. Automatic matches in the
                signature are left out. The block list always applies.
A find, a file that cannot be read or a block list that cannot be read ends
the search with status 1. The report names what was found and never shows
it. Only automatically detected strings have a minimum of 5 characters.
Every nonempty line of the block list is searched for and veiled.

veil copies its input to its output without the strings of this Mac and
without what seems to be a secret: ROOT, the home folder and the temporary
folder become short forms, the rest "***".

scripts/release.sh uses both. Python 3.9 or later, no packages.
"""
import argparse
import codecs
import gzip
import io
import json
import os
import plistlib
import re
import signal
import stat
import subprocess
import sys
import unicodedata
import xml.etree.ElementTree as ET
import zlib
from typing import NamedTuple

LEAST = 5
CODES = (("utf-8", 1), ("utf-16-le", 2), ("utf-16-be", 2), ("utf-32-le", 4), ("utf-32-be", 4))
# Construct these here so the source itself can pass the same search.
ACCOUNT_ROOT = "/Users" + "/"
TEMP_ROOT = "/var/folders" + "/"
# A log has no reliable delimiter for a path with spaces. Hide the rest of
# that line, leaving the next diagnostic intact.
MAC_PATH = r"(?i:(?:/private)?(?:" + ACCOUNT_ROOT + "|" + TEMP_ROOT + r").*)"
JSON_ESCAPE = re.compile(rb"\\/|\\u00([0-9a-fA-F]{2})")
# The first non-space character of a document, allowing for BOMs and
# the zero bytes of wide encodings. Skip unrelated files without decoding.
DOCUMENT = re.compile(rb"^(?:\xef\xbb\xbf|\xff\xfe|\xfe\xff|\0\0\xfe\xff)?[\0 \t\r\n]*([<{\[\"])")
SECRETS = [
    ("an API key", re.compile(rb"sk-[A-Za-z0-9_-]{20,}")),
    ("a GitHub token", re.compile(rb"gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}")),
    ("a private key", re.compile(rb"-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----")),
]
# Runs of ASCII that are spelled in UTF-16 or UTF-32, in either byte order,
# with the place of the first character and the width of one.
WIDE = [
    (re.compile(rb"(?:[\x20-\x7e]\x00){20,}"), 0, 2),
    (re.compile(rb"(?:\x00[\x20-\x7e]){20,}"), 1, 2),
    (re.compile(rb"(?:[\x20-\x7e]\x00{3}){20,}"), 0, 4),
    (re.compile(rb"(?:\x00{3}[\x20-\x7e]){20,}"), 3, 4),
]
BLOCK_LIST = "~/.config/duoloom/public-blocklist.txt"


class Stop(Exception):
    """The search cannot be made, or it found something."""


def answer(*command):
    """What a command prints, or None if it fails or is not there."""
    try:
        result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    except OSError:
        return None
    return result.stdout.decode("utf-8", "replace").strip() if result.returncode == 0 else None


def block_list():
    """The lines of the block list, each with its name.

    No list at the usual place is fine. One that is named, or one that is
    there and cannot be read, is not: the search would pass without it. The
    list is UTF-8 or, with a byte-order mark, UTF-16 or UTF-32, and its
    lines end in any of the three ways.
    """
    path = shown = os.environ.get("DUOLOOM_PUBLIC_BLOCKLIST")
    try:
        if not path:
            path, shown = os.path.expanduser(BLOCK_LIST), BLOCK_LIST
            try:
                os.lstat(path)
            except FileNotFoundError:
                return []
        if not stat.S_ISREG(os.stat(path).st_mode):
            raise Stop("cannot read the block list " + shown)
        with open(path, "rb") as file:
            data = file.read()
    except OSError:
        raise Stop("cannot read the block list " + shown) from None
    code = "utf-8"
    marks = [(codecs.BOM_UTF32_LE, "utf-32-le"), (codecs.BOM_UTF32_BE, "utf-32-be"), (codecs.BOM_UTF8, "utf-8"),
             (codecs.BOM_UTF16_LE, "utf-16-le"), (codecs.BOM_UTF16_BE, "utf-16-be")]
    for mark, name in marks:
        if data.startswith(mark):
            data, code = data[len(mark):], name
            break
    try:
        text = data.decode(code)
    except UnicodeDecodeError:
        text = "\0"
    if "\0" in text:
        raise Stop("cannot read the block list " + shown + ": save it as UTF-8")
    return [(f"line {number} of the block list", line) for number, line in enumerate(re.split("\r\n|\r|\n", text), 1)]


class Term(NamedTuple):
    name: str
    text: str
    explicit: bool = False

    @property
    def active(self):
        return self.explicit or len(self.text) >= LEAST


def fold(text):
    """Compare canonically equivalent spellings, including case expansions."""
    return unicodedata.normalize("NFC", text).casefold()


def spellings(text):
    """The ways a string is written: as given, composed and decomposed.

    A text is compared as it is written and once more composed. As it is
    written first: a combining mark after a name would join its last letter
    in the composed text, and the name would not be found there.
    """
    return {form.casefold() for form in (text, unicodedata.normalize("NFC", text), unicodedata.normalize("NFD", text))}


def strings(any_mac, root, strict):
    """What to look for. Explicit terms override any automatic exceptions.

    strict is for a search, which must not pass without a string it was
    asked to look for. The veil takes what it can get.
    """
    listed = []
    if any_mac:
        listed += [("a folder of an account", ACCOUNT_ROOT), ("a temporary folder of a Mac", TEMP_ROOT)]
    if root is not None:
        account = answer("id", "-un")
        if not account and strict:
            raise Stop("cannot tell the account of this Mac")
        listed += [
            ("the home folder of this account", os.environ.get("HOME")),
            ("the folder of this repository", root),
            ("the name of this account", account),
            # Not every Mac has these. What is not set cannot be found either.
            ("the full name of this account", answer("id", "-F")),
            ("the name of this Mac", answer("scutil", "--get", "ComputerName")),
            ("the network name of this Mac", answer("scutil", "--get", "LocalHostName")),
            ("the git address of this Mac", answer("git", "config", "--global", "user.email")),
            ("the git address of this repository", answer("git", "-C", root, "config", "user.email")),
        ]
    terms = {}
    for name, text in listed:
        text = (text or "").strip()
        if text:
            terms.setdefault(text, Term(name, text))
    if root is not None:
        try:
            for name, text in block_list():
                text = text.strip().strip("\ufeff").strip()
                if text:
                    terms[text] = Term(name, text, explicit=True)
        except Stop:
            if strict:
                raise
    return list(terms.values())


def veil_for(terms, root=None, any_mac=False):
    """Replace sensitive spans without changing the case of the rest."""
    swaps = {}

    def swap(text, new):
        for spelling in spellings(text):
            swaps[spelling] = new

    for term in terms:
        if term.active:
            swap(term.text, "***")
    if any_mac:
        # Hide the whole path below, after abbreviating familiar paths.
        swaps.pop(fold(ACCOUNT_ROOT), None)
        swaps.pop(fold(TEMP_ROOT), None)
    if root is not None:
        swap(root + "/", "")
        swap(root, ".")
        temporary = os.environ.get("TMPDIR", "").rstrip("/")
        if len(temporary) >= LEAST:
            swap("/private" + temporary, "$TMPDIR")
            swap(temporary, "$TMPDIR")
        home = os.environ.get("HOME", "").rstrip("/")
        if len(home) >= LEAST:
            swap(home, "~")
    keys = sorted(swaps, key=len, reverse=True)
    patterns = []
    if any_mac:
        # Only a complete folder name takes precedence over hiding a
        # foreign path. Two account names may have a common prefix.
        for key in keys:
            if swaps[key] != "***":
                patterns.append(re.escape(key) + ("" if key.endswith("/") else r"(?=/|$)"))
        patterns.append(MAC_PATH)
    patterns.extend(map(re.escape, keys))
    pattern = re.compile("|".join(patterns)) if patterns else None

    def path_char(match):
        char = bytes([int(match[1], 16)]) if match[1] else b"/"
        return char if char.isalpha() or char == b"/" else match[0]

    def veil(data):
        # A tool may print JSON in the middle of a diagnostic. Recognise
        # escaped slashes and letters without rewriting unrelated logs.
        if any_mac and b"\\" in data:
            plain = JSON_ESCAPE.sub(path_char, data)
            if re.search(MAC_PATH, os.fsdecode(plain)):
                data = plain
        # Mask keys before a short term can split one into unrecognisable pieces.
        for _, secret in SECRETS:
            data = secret.sub(b"***", data)
        text = os.fsdecode(data)
        if pattern:
            # As it is written first, then composed: see spellings().
            text = mask(unicodedata.normalize("NFC", mask(text)))
        return os.fsencode(text)

    def mask(text):
        folded = text.casefold()
        if not pattern.search(folded):
            return text
        # A character such as sharp s folds to two. Map both back to it.
        indices = [i for i, char in enumerate(text) for _ in char.casefold()]
        pieces, end = [], 0
        for match in pattern.finditer(folded):
            pieces.append(text[end:indices[match.start()]])
            pieces.append(swaps.get(match.group(), "***"))
            end = indices[match.end() - 1] + 1
        return "".join(pieces) + text[end:]
    return veil


def is_key(view, match):
    """Whether "sk-" and what follows it is a key and not the end of a word.

    "task-list-item-checkbox-wrapper" is no key. A key begins a word, or it
    has a capital, a digit or 20 letters in a row. The byte before it does
    not make it a word either if it is the length of the key: that is how a
    binary property list and other formats write a string.
    """
    before = view[max(match.start() - 1, 0):match.start()]
    if not re.match(rb"[A-Za-z0-9_-]", before):
        return True
    if re.search(rb"[A-Z0-9]|[a-z]{20}", match.group()[3:]):
        return True
    return before[0] <= len(match.group())


def xml_plist(data):
    """Read the first element after any prologue. Ignore unrelated XML."""
    try:
        _, root = next(ET.iterparse(io.BytesIO(data), events=("start",)))
    except (ET.ParseError, LookupError, ValueError, StopIteration):
        # macOS also reads UTF-32 and declarations following a comment or
        # whitespace. Convert in memory, without echoing the input or errors.
        if sys.platform != "darwin":
            return None
        result = subprocess.run(["/usr/bin/plutil", "-convert", "binary1", "-o", "-", "--", "-"],
                                input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if result.returncode == 1:  # Not a property list.
            return None
        result.check_returncode()
        return plistlib.loads(result.stdout, fmt=plistlib.FMT_BINARY)
    # A value without the surrounding plist element is also valid on macOS.
    if root.tag in ("plist", "dict", "array", "data", "string"):
        return plistlib.loads(data, fmt=plistlib.FMT_XML)
    return None


def values_of(value):
    """Every string and every piece of data in a property list or JSON."""
    if isinstance(value, str):
        yield value.encode("utf-8", "surrogatepass")
    elif isinstance(value, (bytes, bytearray)):
        yield bytes(value)
    elif isinstance(value, dict):
        for key, item in value.items():
            yield from values_of(key)
            yield from values_of(item)
    elif isinstance(value, (list, tuple)):
        for item in value:
            yield from values_of(item)


class Search:
    """Looks for the strings and for secrets and keeps what it found."""

    def __init__(self, terms, signer):
        self.short = [term.name for term in terms if not term.active]
        self.shown = [term for term in terms if term.active and not term.explicit and fold(term.text) in fold(signer)]
        self.wanted = [(term.name, spellings(term.text)) for term in terms if term.active and term not in self.shown]
        # A match can straddle two chunks. Allow four bytes per character
        # and enough room for each character in its decomposed spelling.
        self.overlap = max((16 * len(word) for _, words in self.wanted for word in words), default=0)
        self.found = []
        self.files = 0

    def note(self, where, what):
        if (where, what) not in self.found:
            self.found.append((where, what))

    def words(self, where, data):
        if not self.wanted:
            return
        # A disk image can contain text at any byte offset. Decode bounded
        # windows, one encoding and one alignment at a time.
        step = max(256 * 1024, self.overlap)
        for start in range(0, len(data), step):
            chunk = data[start:start + step + self.overlap]
            if not chunk.strip(b"\x00"):
                continue
            for code, width in CODES:
                if width == 4 and b"\x00" not in chunk:
                    continue
                for offset in range(width):
                    text = chunk[offset:].decode(code, "replace")
                    # As it is written and composed: see spellings().
                    views = {text.casefold(), fold(text)}
                    for name, words in self.wanted:
                        if any(word in view for word in words for view in views):
                            self.note(where, name)

    def content(self, where, data):
        self.words(where, data)
        views = [b"\n".join(run.group()[first::width] for run in runs.finditer(data)) for runs, first, width in WIDE]
        for view in [data] + views:
            for kind, pattern in SECRETS:
                if any(kind != "an API key" or is_key(view, match) for match in pattern.finditer(view)):
                    self.note(where, kind)
        if data[:2] == b"\x1f\x8b":
            try:
                self.content(where + ", unpacked", gzip.decompress(data))
            except (OSError, EOFError, zlib.error):
                pass
        # A plist can hide data in Base64 and JSON can escape slashes
        # and letters. Inspect the decoded keys and values as well.
        if data.startswith(b"bplist00"):
            try:
                value = plistlib.loads(data, fmt=plistlib.FMT_BINARY)
            except plistlib.InvalidFileException:
                return
        else:
            start = DOCUMENT.match(data)
            if not start:
                return
            if start[1] == b"<":
                # plistlib's format probe misses XML starting with a
                # comment, whitespace or a DOCTYPE without a declaration.
                value = xml_plist(data)
            elif b"\\" in data:
                try:
                    # Retain every pair, even when keys repeat.
                    value = json.loads(data, object_pairs_hook=list)
                except ValueError:
                    return  # Not a JSON document.
            else:
                return
        for item in values_of(value):
            self.content(where, item)

    def file(self, where, path):
        try:
            with open(path, "rb") as file:
                data = file.read()
        except OSError:
            self.note(where, "a file that cannot be read")
            return
        self.files += 1
        self.content(where, data)

    def folder(self, top):
        def unreadable(error):
            self.note(os.path.relpath(error.filename, top), "a folder that cannot be read")

        for folder, folders, names in os.walk(top, onerror=unreadable):
            for name in folders + names:
                path = os.path.join(folder, name)
                where = os.path.relpath(path, top)
                self.content("the name of " + where, os.fsencode(where))
                try:
                    mode = os.lstat(path).st_mode
                except OSError:
                    self.note(where, "a file that cannot be read")
                    continue
                if stat.S_ISLNK(mode):
                    try:
                        self.content("the target of " + where, os.fsencode(os.readlink(path)))
                    except OSError:
                        self.note(where, "a link that cannot be read")
                elif stat.S_ISREG(mode):
                    self.file(where, path)
                elif not stat.S_ISDIR(mode):
                    self.note(where, "a file that cannot be read")

    def attributes(self, top):
        """Others than the provenance mark can tell where a file came from."""
        try:
            result = subprocess.run(["xattr", "-rs", top], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True)
        except (OSError, subprocess.CalledProcessError):
            self.note(".", "extended attributes that cannot be read")
            return
        for line in result.stdout.splitlines():
            path, _, name = line.rpartition(b": ")
            if path and name != b"com.apple.provenance":
                where = os.path.relpath(os.fsdecode(path), top)
                self.note(where, "the extended attribute " + name.decode("utf-8", "replace"))


def search(arguments):
    terms = strings(arguments.any_mac, arguments.this_mac, strict=True)
    look = Search(terms, arguments.signer)
    for top in arguments.paths:
        name = os.path.basename(top)
        try:
            mode = os.stat(top).st_mode
        except OSError:
            look.note(name, "a file that cannot be read")
            continue
        if stat.S_ISDIR(mode):
            if arguments.attributes:
                look.attributes(top)
            look.folder(top)
        elif stat.S_ISREG(mode):
            look.content("the name of " + name, os.fsencode(name))
            look.file(name, top)
        else:
            look.note(name, "a file that cannot be read")
    if look.found:
        lines = [where + ": " + what for where, what in look.found]
        lines = lines[:20] + ["and more"] * (len(lines) > 20)
        raise Stop("this must not be published. What was found is named, not shown:\n  " + "\n  ".join(lines))
    scope = ""
    if arguments.this_mac is not None:
        scope = f" for {len(look.wanted)} strings of this Mac,"
    elif arguments.any_mac:
        scope = " for the folders of any Mac,"
    print(f"Privacy:      {look.files} files and their names searched{scope} for keys and tokens: nothing")
    if look.shown:
        print(f"              {len(look.shown)} more not searched for: the Developer ID signature shows them")
    if look.short:
        print(f"              {len(look.short)} more not searched for, shorter than {LEAST} characters: "
              + ", ".join(look.short))


def veil(arguments):
    # An interrupt is for the script that writes. Its last words still pass.
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    terms = strings(arguments.any_mac, arguments.this_mac, strict=False)
    change = veil_for(terms, arguments.this_mac, arguments.any_mac)
    out = sys.stdout.buffer
    for line in sys.stdin.buffer:
        if out is None:
            continue
        try:
            out.write(change(line))
            out.flush()
        except OSError:
            # Nobody reads any more. The script that writes must not be
            # stopped by that, so its output is read to the end.
            out = None
            os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    searching = commands.add_parser("search")
    searching.add_argument("--any-mac", action="store_true")
    searching.add_argument("--this-mac", metavar="ROOT")
    searching.add_argument("--attributes", action="store_true")
    searching.add_argument("--signer", default="")
    searching.add_argument("paths", nargs="+", metavar="PATH")
    veiling = commands.add_parser("veil")
    veiling.add_argument("--this-mac", metavar="ROOT")
    veiling.add_argument("--any-mac", action="store_true")
    arguments = parser.parse_args()
    if arguments.command == "veil":
        veil(arguments)
        return
    try:
        search(arguments)
    except Exception as error:  # whatever went wrong, the search did not pass
        # The message can hold a name or a path. It is veiled like a find.
        terms = strings(arguments.any_mac, arguments.this_mac, strict=False)
        change = veil_for(terms, any_mac=arguments.any_mac)
        text = str(error) if isinstance(error, Stop) else f"the search failed, {type(error).__name__}: {error}"
        sys.exit("privacy-search: " + os.fsdecode(change(os.fsencode(text))))


if __name__ == "__main__":
    main()
