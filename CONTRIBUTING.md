# Contributing to DuoLoom

Bug reports, questions and pull requests are welcome.

## Reporting a problem

Open an issue with the DuoLoom version, the macOS version, the Mac model,
the service and model you use and the input source you type with. The
version is in the name of the disk image and in Finder ▸ Get Info.

Please do not paste text you are not allowed to share, and never an API key.
A short made-up sentence that shows the same problem is ideal.

For security problems see [SECURITY.md](SECURITY.md).

## Building and testing

The README lists the requirements and the build command. Before sending a
change, run the tests:

```sh
scripts/dev-build.sh test        # unit tests: no windows, no keyboard focus
scripts/test-live.sh             # also the tests that drive the real windows
scripts/test-network.sh          # TLS, redirects and the keychain, without a real key
```

Quit DuoLoom before you run them. `scripts/test-live.sh` opens DuoLoom's
windows and takes the keyboard for about a minute, so leave the Mac alone
while it runs.

`scripts/test-network.sh` makes its test certificates with `openssl` and
needs OpenSSL 3.4 or later first in your `PATH`, for example from Homebrew.
The LibreSSL that comes with macOS lacks two options of `openssl x509` that
the script uses, and the script stops with a message that says so.

GitHub checks every push to `main` and every pull request with Xcode 27.3
(`.github/workflows/ci.yml`). It runs the unit tests and
`scripts/test-release.sh`, searches the source for private paths and keys
and builds the universal Release app.

A change to the translation instructions in
`DuoLoom/Service/TranslationInstruction.swift` is not judged by reading it.
The maintainer runs the old and the new instructions in turns on the same
sentences with a real service and keeps the change only if the translations
show that it helps and that nothing gets worse. The tool for this comparison
is not part of this repository, so say in the pull request which
translations the change is meant to improve.

## Packaging

Published disk images come from `scripts/release.sh` on the maintainer's
Mac. It archives the Release configuration, signs the app with a Developer
ID, has Apple notarize the app and the disk image, and checks the result.
It also searches the app and the disk image for the folders and names of
the Mac that built them and for keys, and stops if it finds any. The search
is `scripts/privacy-search.py`. The same script veils what the release
script prints, so that the log of a run names no folder of that Mac.

`scripts/release.sh --verify IMAGE` repeats the checks of the signature and
of the notarization on any disk image, for example on one you downloaded,
and searches it for keys and for the folders of any Mac. It gives the same
answer on every Mac. The names of the Mac that built an image are searched
only there, with `--built-here`.

After a change to `scripts/release.sh`, `scripts/release-output.py` or
`scripts/privacy-search.py`, run `scripts/test-release.sh`. It plants
made-up keys and names in a scratch folder and needs no build, no signature
and no network.

Without a Developer ID, `scripts/package_dmg.sh path/to/DuoLoom.app` packs
an app you built into an unsigned disk image for local use.

## Ground rules

- No third-party dependencies, no analytics and no telemetry.
- Drafts and translations stay in memory. Never write them to a log, the
  preferences, a cache or a file.
- API keys exist only in the login keychain. Never put one in the
  preferences, a file, a log or a test.
- The App Sandbox stays on, with outgoing network connections as its only
  other entitlement.
- Tests never read or write the content of the system clipboard. The test
  windows use a private pasteboard.
- Add a test with every fix and feature.
- Code, comments, commit messages and everything the app shows are in
  English. Commit subjects are short imperative sentences.

Comments refer to sections of the design specification (`SPEC §5.1`), to its
acceptance tests (`R09`), to milestones (`M4.2`) and to decisions (`D11`).
Those documents are kept outside this repository. Ask in an issue if a
reference needs explaining.

## How changes land

This repository is published from the maintainer's development tree. An
accepted pull request is applied there and appears here with the next
update, so it is closed rather than merged with the button, and the commit
that lands may differ from yours. You are credited in the changelog.

By contributing you agree that your work is released under the
[MIT License](LICENSE).
