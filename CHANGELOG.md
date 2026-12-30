# Changelog

Notable changes to DuoLoom are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the versions
follow [Semantic Versioning](https://semver.org/).

## [1.0.0] - 2026-12-30

### Added

- **Write in English.** A panel that opens with ⌃⌥A over the app you are
  in, also over an app in full screen. It translates a draft in Chinese, or
  in Chinese mixed with English, when you press ↩, copies the finished
  translation once and returns to the app you came from with the next ↩.
  It never translates while you are still typing.
- Five styles for the English: Natural, Prompt, Casual, Formal and
  Academic. The choice is remembered. Changing the style of a finished
  translation translates the draft again.
- **Read in Chinese.** A resizable window with two columns that opens with
  ⌃⌥S. It translates English into Simplified Chinese half a second after
  you stop typing and at once when you paste. It never copies by itself.
- Translations are shown while they are written and can be stopped. A
  translation that ends early keeps what arrived and is marked as
  incomplete.
- A check of technical content after every complete translation: code in
  backticks and fences, links, long options such as `--dry-run`, decimals,
  and values with a unit, also in ranges. If one of them is missing or
  changed, the place is shown and the Write panel does not copy by itself.
  You can still copy by hand. What cannot be judged for certain, such as an
  option that the source does not have or code that lost its backticks, is
  copied with a remark.
- Services: OpenAI, DeepSeek and any Chat Completions API at an `https://`
  address, with several models each, a model for each window and a
  connection test.
- API keys are stored in the login keychain together with the address they
  were saved for, and are sent only there. A redirect to another address is
  not followed, and a failed certificate check ends the request.
- Drafts and translations are kept in memory only. **Clear Both Windows**
  in the settings removes them at once.
- In the menu bar and the Dock, with global shortcuts that can be changed
  or turned off, **Keep on Top** for each window, **Open at Login** and a
  Write panel that remembers where you put it.
- A universal app for Apple Silicon and Intel, in the App Sandbox, signed
  with a Developer ID and notarized by Apple.

### Known limitations

- DuoLoom needs your own API key and a network connection. It has no
  offline translation.
- The directions are fixed. The Write panel skips a draft without Chinese
  characters, and the reading window translates into Simplified Chinese
  only.
- The interface is in English.
- The check of technical content compares literal items. It cannot tell
  whether a translation means what the source means.
- Nothing is saved. There is no history of translations, and quitting
  clears both windows.

### Compatibility and testing

- Tested on macOS 27 with Apple Silicon.
- Built as a universal binary for Apple Silicon and Intel.
- Translation quality has been evaluated with OpenAI.
- Custom Chat Completions services are supported but have not yet been
  verified with a live account.
- macOS 15.2–26, Intel Macs, input methods other than the system's Pinyin
  and ABC, multiple displays, VoiceOver and system proxy exceptions remain
  unverified.
