#!/usr/bin/env python3
"""Search files for what must stay on the Mac that made them, or veil it.

    privacy-search.py search [--any-mac] [--this-mac ROOT] [--attributes]
                             [--signer NAME] PATH…
    privacy-search.py veil [--this-mac ROOT]

search looks into files and folders: in the content, also inside gzip and
property lists, in the names and in the targets of links, in UTF-8, UTF-16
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
  --signer      the name of a Developer ID. Strings in it are left out,
                every signature shows them.
A find, a file that cannot be read or a block list that cannot be read ends
the search with status 1. The report names what was found and never shows
it. Strings shorter than 5 characters are not searched for, they turn up by
chance, and the report says which.

veil copies its input to its output without the strings of this Mac and
without what seems to be a secret: ROOT, the home folder and the temporary
folder become short forms, the rest "***".

scripts/release.sh uses both. Python 3.9 or later, no packages.
"""
import argparse
import codecs
import gzip
import os
import plistlib
import re
import signal
import subprocess
import sys
import zlib

LEAST = 5
CODES = ("utf-8", "utf-16-le", "utf-16-be", "utf-32-le", "utf-32-be")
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
    if not path:
        path, shown = os.path.expanduser(BLOCK_LIST), BLOCK_LIST
        if not os.path.lexists(path):
            return []
    try:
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


def strings(any_mac, root, strict):
    """What to look for, as a dictionary from each string to its name.

    strict is for a search, which must not pass without a string it was
    asked to look for. The veil takes what it can get.
    """
    listed = []
    if any_mac:
        listed += [("a folder of an account", "/Users/"), ("a temporary folder of a Mac", "/var/folders/")]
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
        try:
            listed += block_list()
        except Stop:
            if strict:
                raise
    names = {}
    for name, text in listed:
        text = (text or "").strip().strip("\ufeff").strip()
        if text:
            names.setdefault(text, name)
    return names


def veil_for(wanted, root=None):
    """A function that takes those strings and what seems a secret out of bytes.

    With root, the paths of this Mac become short forms first, so that a
    message still tells where a file is.
    """
    swaps = []
    if root is not None:
        swaps += [(root + "/", ""), (root, ".")]
        temporary = os.environ.get("TMPDIR", "").rstrip("/")
        if len(temporary) >= LEAST:
            swaps += [("/private" + temporary, "$TMPDIR"), (temporary, "$TMPDIR")]
        home = os.environ.get("HOME", "").rstrip("/")
        if len(home) >= LEAST:
            swaps.append((home, "~"))
    swaps += [(text, "***") for text in wanted]
    # The longest first: one of these can be the beginning of another.
    swaps.sort(key=lambda swap: len(swap[0]), reverse=True)
    patterns = [(re.compile(re.escape(os.fsencode(old)), re.IGNORECASE), os.fsencode(new)) for old, new in swaps]
    patterns += [(pattern, b"***") for _, pattern in SECRETS]

    def veil(text):
        for pattern, new in patterns:
            text = pattern.sub(lambda match, new=new: new, text)
        return text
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


def values_of(value):
    """Every string and every piece of data in a property list."""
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

    def __init__(self, names, signer):
        self.short = [name for text, name in names.items() if len(text) < LEAST]
        self.shown = [text for text in names if len(text) >= LEAST and text.lower() in signer]
        self.wanted = [text for text in names if len(text) >= LEAST and text not in self.shown]
        self.forms = [(names[text], text.encode(code, "surrogatepass").lower()) for text in self.wanted for code in CODES]
        self.found = []
        self.files = 0

    def note(self, where, what):
        if (where, what) not in self.found:
            self.found.append((where, what))

    def content(self, where, data):
        lower = data.lower()
        for name, form in self.forms:
            if form in lower:
                self.note(where, name)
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
        # A property list writes its strings in ways that hide where one
        # begins, and its data in Base64. Each value is searched by itself.
        if data[:8] == b"bplist00" or data[:64].lstrip()[:5] in (b"<?xml", b"<plis"):
            try:
                values = list(values_of(plistlib.loads(data)))
            except Exception:  # not a property list after all
                values = []
            for value in values:
                self.content(where, value)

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
                self.content("the name of " + where, os.fsencode(name))
                if os.path.islink(path):
                    try:
                        self.content("the target of " + where, os.fsencode(os.readlink(path)))
                    except OSError:
                        self.note(where, "a link that cannot be read")
                elif os.path.isfile(path):
                    self.file(where, path)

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
    names = strings(arguments.any_mac, arguments.this_mac, strict=True)
    look = Search(names, arguments.signer.lower())
    for top in arguments.paths:
        if os.path.isdir(top):
            if arguments.attributes:
                look.attributes(top)
            look.folder(top)
        else:
            look.file(os.path.basename(top), top)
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
    names = strings(False, arguments.this_mac, strict=False)
    change = veil_for([text for text in names if len(text) >= LEAST], arguments.this_mac)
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
    commands.add_parser("veil").add_argument("--this-mac", metavar="ROOT")
    arguments = parser.parse_args()
    if arguments.command == "veil":
        veil(arguments)
        return
    try:
        search(arguments)
    except Exception as error:  # whatever went wrong, the search did not pass
        # The message can hold a name or a path. It is veiled like a find.
        names = strings(arguments.any_mac, arguments.this_mac, strict=False)
        change = veil_for([text for text in names if len(text) >= LEAST])
        text = str(error) if isinstance(error, Stop) else f"the search failed, {type(error).__name__}: {error}"
        sys.exit("privacy-search: " + os.fsdecode(change(os.fsencode(text))))


if __name__ == "__main__":
    main()
