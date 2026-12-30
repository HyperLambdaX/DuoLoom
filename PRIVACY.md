# Privacy in DuoLoom

DuoLoom sends text directly from your Mac to the translation service you
choose for each window. It has no account system or translation server of
its own. The app includes no analytics, tracking or automatic crash reporting.

## When text leaves your Mac

- **Write in English** sends the draft when you request a translation. Changing
  the style after translating can send the draft again.
- **Read in Chinese** translates automatically. Pasting starts a request
  immediately. After you type, a pause of about half a second can start a
  new request with the full text in the input pane.
- **Test Connection** sends a fixed sample sentence to the selected model.
  It does not use the contents of either window.

Each request includes the model ID, translation instructions, text and any
model-specific options. DuoLoom sends the API key in the HTTPS authorization
header to the service address associated with that key. It refuses redirects
and uses an ephemeral network session with cookies and caching disabled.

The provider may charge for requests and retain the data under its own
policies. For a custom service, check who operates the endpoint before
entering a key. Stopping a translation cannot retract text already sent.

## What stays on your Mac

- **Drafts and translations** stay in memory while the app runs. Closing a
  window can leave its text available when you reopen it. DuoLoom keeps no
  translation history on disk. Quit the app or use **Clear Both Windows**
  in Settings to clear the text and undo history.
- **API keys** are stored in the macOS login keychain. The app can keep a
  key in memory while running. Delete a service in **Settings ▸ Services**
  to remove its saved key. Do this before uninstalling DuoLoom.
- **Preferences** include service names and addresses, model settings,
  shortcuts and window preferences. Enter secrets only in the API key field.

## Clipboard

DuoLoom reads clipboard text when you ask it to paste. It also checks the
clipboard change count to tell whether a previous copy is still current.
**Auto-Copy English** is on by default. You can turn it off in
**Settings ▸ General**. Other apps, including clipboard managers, may read
or keep copied text. Clearing the windows or quitting leaves the system
clipboard unchanged.

For private security reports, see [SECURITY.md](SECURITY.md). Use made-up
text and omit credentials from reports and screenshots.
