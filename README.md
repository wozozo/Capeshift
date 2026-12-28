<p align="center">
  <img src="site/icon.png" width="128" alt="Capeshift icon">
</p>

# Capeshift

A macOS menu bar app that opens a command palette with **⌥ Space**. Launch apps, capture the screen, copy text from it, and arrange windows by typing a name, or assign a key to anything you use often.

Capeshift is in development (0.1.0). There is no download yet, so you need to build it from source.

## Features

- **Search and launch**: find apps and commands, search the web, calculate, convert units and currencies, open saved links (Quicklinks), and run shortcuts from the Shortcuts app
- **Capture**: capture an area, join a scrolling area into one tall image, copy text from the screen, and annotate with arrows, text, mosaic, or blackout
- **Windows**: halves, quarters, thirds, two thirds, maximize, and moving between displays
- **Mouse**: customize an MX Master 4 on a Logi Bolt USB receiver. Assign buttons per app, run Capeshift commands, tune both scroll wheels and adjust SmartShift, hardware DPI, sensitivity and pointer acceleration.
- **Typing**: key remapping, snippets with automatic expansion, and clipboard history
- **Translation and summaries**: translate or summarize the text you selected in any app, then copy the result or put it in place of the original (needs an OpenCode Go API key)
- **AI commands**: write your own prompts and run them on the selected text or the open page, each with the model and reasoning you choose (needs an OpenCode Go API key)
- **AI chat**: chat with the model you choose in a window of its own, come back to earlier chats, and press ⌘J on a summary or another answer to ask more about it. The model can ask you multiple-choice questions while it answers. If you turn it on, the model can search the web while it answers and list its sources, for $0.01 a search (needs an OpenCode Go API key)
- **Web page summaries**: summarize the page open in Chrome or Safari (needs the [Raycast Companion](https://www.raycast.com/browser-extension) extension and an OpenCode Go API key; the Raycast app isn't needed)
- **YouTube summaries**: summarize the video open in Chrome or Safari from its captions, with key points and quotes (needs the same extension and API key)
- **Links and meetings**: open links in a browser or Chrome profile based on rules, see your next event, and join meetings
- **System commands**: appearance, sleep, screen lock, volume, media playback, Trash, and more
- **Import and sync**: import from Raycast, and sync settings and chats between Macs through a folder in iCloud Drive or Dropbox

## Build

Requires macOS 14 or later and Xcode. There are no external dependencies.

```sh
xcodebuild -project Capeshift.xcodeproj -scheme Capeshift -configuration Release -derivedDataPath "$PWD/DerivedData" build
open DerivedData/Build/Products/Release/Capeshift.app
```

If `xcodebuild` fails because it points to the Command Line Tools, run `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` first.

Builds are ad hoc signed by default, so macOS may ask for permissions again after a rebuild. To avoid this, name a code signing certificate from your keychain in `App/Local.xcconfig`. A self-signed certificate works. Don't commit this file.

```
CODE_SIGN_IDENTITY = Your Certificate Name
```

## Usage

The palette opens when you start the app. After that, press **⌥ Space** or use the menu bar icon. Select with ↑↓ and press Return to run.

| Type | Result |
|---|---|
| `ss` | Capture an area and draw on it, or capture it while you scroll |
| `ocr` | Copy text from the screen |
| `left` | Move the window to the left half |
| `12*(3+4)`, `72f to c`, `100 usd to jpy` | Calculate or convert; Return copies the result |
| `g query` | Search Google |

Press ⌘, to open Settings. Assign keys in Apps & Commands, or in Windows for window commands. Clipboard history, snippet expansion, key remapping, translation and summaries, reading web pages, and calendar events are off by default.

### MX Master 4

Open **Settings → Mouse**. Control starts off. Choose All Apps or add an app, then select an assignment next to a button. Use All Apps removes one override. Native leaves that button with the mouse. Do Nothing suppresses it. If a local migration preview is available, review it before applying.

1. Quit other mouse control software, including SteerMouse Manager in Activity Monitor. Closing its settings window alone may leave the manager running.
2. Click Refresh, then Enable. Grant Accessibility when asked. If the top button is still reserved after the other utility has quit, use Release Top Button and Retry.
3. Try Identify Button and press the control you want to find. In Wheel, turn on each custom axis separately. In Pointer, choose Use macOS Settings, Fine-tune macOS or Custom Curve. The last two require a dedicated Bolt receiver. Adjust sensitivity and acceleration separately from the hardware DPI. Hold the comparison control to try the original settings.
4. Choose Restore and Stop in Mouse or the menu bar before switching back to another utility. If recovery is pending, reconnect the same mouse and retry. Keep the receiver connected until restoration completes.

Mouse settings stay on this Mac. The current implementation requires one Bolt receiver and supports the tested MX Master 4 model only.

## Permissions

Searching and opening apps need no permissions. Capeshift asks for the others when a feature needs them.

| Permission | Used for |
|---|---|
| Screen Recording | Capture and text recognition |
| Input Monitoring | Access to the mouse receiver if required by macOS |
| Accessibility | Mouse assignments, arranging windows, pasting, reading the selected text, snippet expansion, key remapping, screen lock, and media playback |
| Automation | Switching appearance, restarting, emptying the Trash, and similar actions |
| Calendars | Showing events and joining meetings |

## Privacy

- No account is needed, and your history stays on your Mac.
- Web searches open in your browser only when you run them. Nothing is sent while you type.
- Exchange rates are fetched from the European Central Bank only when you type a currency conversion. Amounts and input are never sent.
- Translation, summaries, and your AI commands send the text you selected, or the text of the open page, to the model you choose through OpenCode Go, only when you run it. How long the provider keeps it, and whether it may train on it, [depends on the model](https://opencode.ai/docs/go/#privacy). The default is Muse Ember 1.1, which keeps it for 30 days and doesn’t train on it. Settings shows this for each model and gets the list of models from OpenCode Go when you open the AI page. Your API key is stored in the macOS keychain and never synced.
- AI Chat sends the whole chat, with its additional instructions, to the model you choose each time you send a message. Chats are saved on your Mac until you delete them. A chat that continues an answer includes the original text. If you choose to sync chats, they are also saved as plain text in your sync folder, and deleting one deletes it on your other Macs.
- Web search in chats is off until you turn it on. The model then writes search terms, which may include parts of the chat or its attachment, and Capeshift sends them to OpenCode without asking. OpenCode says that it [keeps neither the terms nor the results](https://opencode.ai/docs/console/websearch). The chat keeps the terms and the titles and addresses of the pages found. They open only when you click them.
- Clipboard history, snippets, chats, the prompts of your AI commands, and synced settings are **not encrypted**. A password that isn't marked as sensitive may be saved in the history.

Settings and history are stored in `~/Library/Application Support/Capeshift/`.

## Development

If the tests fail because they use the Command Line Tools, set `DEVELOPER_DIR` as described in [Build](#build).

```sh
swift test --package-path Modules
```

| Path | Contents |
|---|---|
| `App/` | App startup and wiring between modules |
| `Modules/` | Feature modules and tests (Swift package) |
| `site/` | Landing page |

See [DESIGN.md](DESIGN.md) for detailed behavior, module boundaries, and the sync format.
