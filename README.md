<p align="center">
  <img src="Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" height="128" alt="DuoLoom app icon">
</p>

<h1 align="center">DuoLoom</h1>

<p align="center">
  <strong>Write in English. Read in Chinese. Stay in flow.</strong><br>
  A lightweight, native macOS translator for people who think in Chinese and work in English.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.2%2B-000000?style=flat-square" alt="macOS 15.2 or later">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%7C%20Intel-universal-000000?style=flat-square" alt="Universal: Apple Silicon and Intel">
  <img src="https://img.shields.io/badge/models-OpenAI%20%7C%20DeepSeek%20%7C%20compatible-000000?style=flat-square" alt="Uses OpenAI, DeepSeek or a compatible service">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-4c9aff?style=flat-square" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/HyperLambdaX/DuoLoom/releases/latest"><strong>Download</strong></a>
  &nbsp;·&nbsp;
  <a href="#build-from-source"><strong>Build from source</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/HyperLambdaX/DuoLoom/issues/new/choose"><strong>Report an issue</strong></a>
</p>

<p align="center">
  <img src="docs/images/duoloom-write.png" width="565" alt="The Write panel with a Chinese draft, its English translation and the note that it was copied">
</p>

Press ⌃⌥A in any app, write what you mean in Chinese, or in Chinese mixed
with English, and press ↩. DuoLoom turns the draft into natural English and
copies it. Press ↩ once more and you are back in the app you came from,
ready to paste. Press ⌃⌥S for a two-column window that translates English
into Simplified Chinese as you paste or type.

DuoLoom works with your own API key for OpenAI, DeepSeek or a compatible
service. It has no account, no server and no subscription of its own.

## Features

- **Write in English**: a compact panel that floats over the app you are
  working in. One ↩ translates and copies the English, the next ↩ returns
  you to that app. Close the panel and your draft is still there when you
  open it again.
- **Five styles**: Natural, Prompt, Casual, Formal and Academic. Prompt is
  for instructions to an AI assistant: it keeps tasks, their order and their
  limits clear and adds nothing. A style changes the wording, never the
  meaning.
- **Read in Chinese**: a resizable window with the English on the left and
  Simplified Chinese on the right. It translates half a second after you
  stop typing and as soon as you paste. Both windows show a translation
  while it is being written, and you can stop it.
- **Technical text is checked**: the model is told to keep code, commands,
  options, paths, links, numbers and Markdown as they are, and DuoLoom
  compares the finished translation with your text. If code in backticks, a
  link, an option such as `--dry-run`, a decimal or a value with its unit
  is missing or changed, it shows where and does not copy by itself: you
  look at the translation and copy it by hand. What it cannot judge for
  certain, such as an option that your text does not have or code that
  lost its backticks, is copied with a remark. The check compares literal
  items, not the meaning.
- **Your own models**: OpenAI, DeepSeek or any service with a Chat
  Completions API over HTTPS. Choose a model for each window and test the
  connection before you rely on it.
- **Private**: API keys are stored only in the login keychain, and a text
  is sent only to the service you chose for its window. No analytics, no
  telemetry, no history: drafts and translations stay in memory and are
  gone when you quit. [Privacy details](PRIVACY.md)
- **At home on the Mac**: in the menu bar and the Dock, with global
  shortcuts you can change, **Keep on Top** for each window and **Open at
  Login**. DuoLoom sees only what you type or paste into it, so it needs no
  Accessibility, Input Monitoring or Screen Recording permission. It runs
  in the App Sandbox with outgoing network connections as its only
  entitlement.

<details>
<summary>One sentence in the five styles</summary>

The draft is `请先检查这个模块有没有内存泄漏，等我确认后再修改代码。` These are
translations by GPT-6.1 Terra with the instructions of DuoLoom 1.0.0. The
wording differs from run to run and from model to model.

| Style | Translation |
|---|---|
| Natural | Please check this module for memory leaks first. Wait for my confirmation before modifying the code. |
| Prompt | First, check this module for memory leaks. Wait for my confirmation before modifying the code. |
| Casual | Please check this module for memory leaks first. Wait for my confirmation before changing the code. |
| Formal | Please first check this module for memory leaks, and modify the code only after I confirm. |
| Academic | Please first check this module for memory leaks. Modify the code only after I have confirmed. |

</details>

<p align="center">
  <img src="docs/images/duoloom-read.png" alt="The reading window with three English paragraphs on the left and their Simplified Chinese translation on the right">
</p>

## Install

DuoLoom needs **macOS 15.2 or later** and runs on Apple Silicon and Intel
Macs. So far it has been tested only on macOS 27 on Apple Silicon.

1. Download `DuoLoom-<version>.dmg` from the
   [latest release](https://github.com/HyperLambdaX/DuoLoom/releases/latest).
2. Open the disk image and drag **DuoLoom** to **Applications**.
3. Open **DuoLoom**. It is signed with a Developer ID and notarized by Apple,
   so it opens like any other download. The first launch shows **Settings ▸
   Services**, where you [set up a service](#set-up-a-service).

<details>
<summary>Verify the download</summary>

Download the `.sha256` file from the same release into the folder that holds
the disk image and check the checksum. After the installation, ask macOS who
signed the app.

```sh
shasum -a 256 -c DuoLoom-*.dmg.sha256
spctl --assess --verbose=2 /Applications/DuoLoom.app
```

The first command answers `DuoLoom-<version>.dmg: OK` and checks the file of
exactly that name. If your browser saved the download under another name,
such as `DuoLoom-1.0.0 (1).dmg`, because an earlier one was still in the
folder, it checked the earlier one: move that away, rename the new one and
check again.

The second command answers `accepted` and `source=Notarized Developer ID`.

</details>

<details>
<summary>Uninstall</summary>

Delete your services in **Settings ▸ Services** first, which removes their
API keys from the keychain. Then quit DuoLoom and move it to the Trash. Its
settings are in `~/Library/Containers/io.github.hyperlambdax.duoloom`.

</details>

## Set up a service

1. Open **Settings ▸ Services** and click **Add Service…**.
2. Choose the type, fill in the sheet and click **Save**.
   - **OpenAI** or **DeepSeek**: enter your API key. The address and a list
     of models are already there, and you can add or remove models.
   - **Custom**, for any Chat Completions API at an `https://` address:
     enter a name, the base URL and your API key, and add at least one
     model ID.
3. Click the service in the list to open its row. If it has several models,
   choose the one to test. Then click **Test Connection**. It sends one
   fixed sentence to that model, and your provider may charge for it.
4. Under **Models** at the top, choose a model for **Write in English** and
   one for **Read in Chinese**. Unless you turn that off in the sheet, the
   first model of a new service is used for a window that has none yet.

Translation quality has been evaluated with OpenAI. Custom services get the
same kind of request, but none has been verified with a live account yet.

Your text goes to the service you choose for each window, and the retention
policy of that service applies. With **Auto-Copy English** on, which is the
default, a finished translation is put on the clipboard, where clipboard
managers and other apps can read and keep it. You can turn it off in
**Settings ▸ General**.

## Keyboard

| Key | Action |
|---|---|
| ⌃⌥A | Write in English, from any app |
| ⌃⌥S | Read in Chinese, from any app |
| ↩ | Write panel: translate, then return to the previous app |
| ⇧↩ | Write panel: new line |
| Esc or ⌘W | Write panel: close it and keep the draft |
| ⌘↩ | Reading window: translate now |
| Esc | Reading window: stop the translation |
| ⇧⌘C | Copy the whole translation |
| ⌘, | Settings |

Both global shortcuts can be changed or turned off in **Settings ▸ General**.

## Build from source

DuoLoom is built with Xcode 27.3 and Swift 6. It has no third-party
dependencies, and the project signs the app to run locally, so you need no
developer account.

```sh
git clone https://github.com/HyperLambdaX/DuoLoom.git
cd DuoLoom
scripts/dev-build.sh build Release
open build/DerivedData/Build/Products/Release/DuoLoom.app
```

You can also open `DuoLoom.xcodeproj` in Xcode and run the `DuoLoom` scheme.
To the keychain, every build of your own is a different app: it asks for your
permission before it reads a key that another build saved.

[CONTRIBUTING.md](CONTRIBUTING.md) covers the tests, packaging and the rules
for changes.

## License

DuoLoom is released under the [MIT License](LICENSE). It contains no
third-party code. [CHANGELOG.md](CHANGELOG.md) lists what each release
contains and [SECURITY.md](SECURITY.md) how to report a vulnerability.
