# Capeshift design

This document describes the module boundaries, behavior, and sync format of the current implementation. For an overview, build steps, basic usage, and the list of permissions, see [README.md](README.md).

See [Mouse settings](MOUSE.md) for the MX Master 4 design, migration and validation status.

See [Clean Keyboard](KEYBOARD-CLEANING.md) for the timed keyboard pause and recovery behavior.

See [Audio switching and microphone controls](AUDIO.md) for audio switching, implementation status and planned extensions.

See [Process Manager](PROCESSES.md) for direct port lookup, process list and lsof inspector.

## Modules

Capeshift is a single menu bar app, split into an Xcode app target (`App/`) and a Swift package (`Modules/`). It uses no external libraries.

### Dependency rules

- `Modules/Package.swift` enforces the dependencies. Any module can depend on CommandAPI and on Controls, the shared parts of the UI. Only the modules that handle images (Capture, Annotation, OCR, Overlay, and Clipboard) also depend on ImageAccess.
- Feature modules and AppShell never import each other. Only CapeshiftApp connects them, and SettingsBridge, which imports the features whose settings sync.
- CommandAPI depends only on Foundation. Keep feature-specific settings types, OS objects, and enums that list every feature out of it. `Snippet` is there because AppShell, Snippets, and RaycastImport share it.
- Modules expose only the types needed to create, register, and configure the feature. There is no shared AppState, no global variable for looking up services, and no notification bus for all features.

### Ownership and boundaries

| Owner | Owns | Boundary |
|---|---|---|
| CapeshiftApp | Startup order, dependency wiring, workflows, the order of steps for pasting and expanding snippets | Only connects features to each other. `AppDelegate` has the startup order and what features need from each other; each `…Feature` file wires one of them |
| AppShell | The palette and the panels for history, snippets, processes, answers, confirmations, switching devices, and keyboard cleaning; opening and closing them (`PanelHost`); the menu bar; the settings and chat windows; notices; restoring focus | Interprets keys only inside its panels. Doesn't decide search ranking, but sorts the process list |
| Controls | Parts of the UI that features share: rows with an editor, lists of excluded apps, hints, panel shadows, links to System Settings | Knows no feature |
| CommandRuntime | Registering definitions and handlers, type checking, running and canceling | Has no branches for individual command IDs. Leaves the Screen Recording check to an injected handler |
| Input | MX Master 4 control, hotkeys, turned-off items, the F18 layer, key remapping, Clean Keyboard, keyword detection, reading the selected text, sending keys | Returns as soon as it has sent a run request. Doesn't call UI or capture code |
| Launcher | The app index, merging and ranking candidates, usage counts, launching | Doesn't handle history |
| Capture | Capturing the screen, area selection, preventing concurrent captures | Doesn't decide what happens to the capture |
| ImageAccess | Immutable images and references to them, writing PNGs, the interface for drawing on an area (`Markup`) | Doesn't add to history |
| Annotation | The editor, drawn content, undo, flattening | Leaves copying and saving to the handlers passed in |
| OCR | Text recognition | Only returns a string; doesn't copy it |
| Overlay | The thumbnail shown after a capture | Doesn't depend on where the capture came from |
| Clipboard | Reading and writing the pasteboard, detecting changes, deciding what may be recorded, temporary writes and restoring | Doesn't save what it reads. The Copy buttons of the process details and of Browsers write text themselves |
| History | The history SQLite database, search, retention period and item limit | Doesn't touch the pasteboard |
| Preferences | Saving and syncing settings; where and when chats sync | Doesn't read chats. Each feature owns its settings types, defaults, and validation. The synced form of the search settings is here, because the sync format has a field of its own for it |
| SettingsBridge | What syncs: for each section, how to read, validate, and apply it, and its files (`SyncedSections`) | Only connects Preferences with the features |
| WindowLayout | Calculating layouts, moving windows, positions for restoring | Picks the target from the app that was active just before the command was invoked |
| SystemCommands | Defining and running system commands, listing and ending processes, picking colors, opening screens of System Settings | Keeps confirmation text in the definitions but doesn't show the confirmation screen |
| Audio | Volume and speaker mute, choosing devices, profiles, microphone mute and hold modes, spoken announcements, settings | Doesn't handle keys or show notices |
| Snippets | Snippets, placeholders, import, the editor | Doesn't touch the pasteboard or keys |
| RaycastImport | Decrypting and reading `.rayconfig`, the import screen | CapeshiftApp does the saving, through each feature |
| Meetings | Reading events, detecting meeting links, the menu bar item and the join screen | Neither changes nor saves events |
| Browsers | Deciding where to open a link, the chooser, launching browsers | Doesn't save URLs or change Chrome's files |
| Calculator | Expressions, units, and currencies; fetching exchange rates | The calculation functions neither use the network nor save anything |
| Quicklinks | Registering links, replacing `{query}`, opening links | Launcher decides the ranking |
| Assistant | Requests to OpenCode Go, the list of its models, the model of each command, the user’s AI commands, storing the API key, settings, the chats, the tools that models call in them, web searches through OpenCode, their files in the sync folder, and the content of their window | Doesn't read the selection. Saves only chats, never the text or the result of a command that isn't continued in one |
| BrowserPages | Communicating with Raycast Companion, reading the text of the visible tab, settings | Doesn't save the page text. Never asks the extension to run scripts or read browsing history |
| AppleShortcuts | Listing and running shortcuts from the Shortcuts app | Doesn't save the list or the names. Launcher decides the ranking |

## Running commands

A command uses the same definition and handler whether it is run from the palette, a key, the menu bar, or a thumbnail.

- A `Descriptor` holds the ID, display name, aliases, input and output types, confirmation text, and so on. Paired with a handler, it forms an `Action`, which is registered with the Runtime.
- IDs are independent of display names. Never reuse a retired ID for another purpose.
- An `Invocation` holds the target display and the app that was active just before the command was invoked. The frontmost app is not looked up again after the palette appears.
- A workflow runs `Action`s with matching types in order. If one is canceled or fails, the rest don't run, so copying comes last.
- At startup, the Runtime detects duplicate IDs, missing references, and type mismatches. It disables only the affected commands and shows them in Settings.
- Commands that need confirmation ask before they are passed to the Runtime, wherever they are run from. Cancel is selected by default.
- Cancellation is not reported as a failure.

| Workflow | Order |
|---|---|
| `screen.preview` | capture.choose, which passes the image on to the thumbnail, the clipboard, or a file |
| `screen.text` | capture.region → vision.readText → clipboard.writeText |
| `screen.copy` | capture.region → clipboard.writeImage |
| `image.edit` | image.annotate → overlay.show |
| `image.text` | vision.readText → clipboard.writeText |
| `calculator.copy` | clipboard.writeText |
| `answer.copy` | clipboard.writeText |

The UI runs on the main thread. Indexing and text recognition run asynchronously. Key monitoring runs on its own thread and never waits for the UI or asynchronous work to finish.

## Feature behavior

### Palette and search

- Results are ranked by exact match, prefix match, substring match, then characters that match only in order. Within the same rank, items used more often come first, and system commands, window commands, Apple shortcuts, and screens of System Settings come later.
- When input can be read in more than one way, web search keywords and engine names take priority, then Quicklink keywords, then names. Exact and prefix matches on app names still stay above web searches.
- The Return that confirms a Japanese input conversion doesn't run anything.
- The app index is built at startup. Newly added apps appear only after a restart.
- The index covers `/Applications`, `~/Applications`, the system app folders, and apps installed by Homebrew formulas. An app from a formula is left out if the same app, by Bundle ID, was already found. Apps are found by their English name, by the name Finder shows in the Mac's language, and by the other names Spotlight knows, such as iCal for Calendar.
- Screens of System Settings open by a link with the bundle ID of their extension. The list is fixed, so a screen that a Mac doesn't have, such as Mouse, still appears.
- Calculations are rounded to 10 decimal places and conversions to 4. Conversion results with an absolute value below 1 use 4 significant digits. `200+10%` is 220. `mb` means bytes and `Mb` means bits.
- Currencies use the ECB reference rates. Rates are not fetched again for 6 hours, and saved rates are used when offline. If the target currency is omitted, the currency of the Mac's region is used.
- Quicklinks can't open files or scripts.
- Apple shortcuts run through `/usr/bin/shortcuts`. The list is reloaded in the background at startup and each time the palette or Settings opens. If it can't be loaded, the previous list is used. No input is passed and no output is shown.

### Menu, palette and settings icons

Use the same icons across all three surfaces: a small multicolor drawing on a vivid rounded tile. [IconTile](Modules/Sources/AppShell/CommandIcon.swift) draws them the same in light and dark and on selected rows. Keep app icons, color swatches and the template status bar mark intact.

Keep the colors saturated. Use graphite and black for system and utility features, and red for mute, delete and quit actions. Avoid purple tiles, sparkles and thin line art, which look generated.

1. Set the command’s symbol on its `Descriptor`. For a submenu, set the symbol in `connectMenu` in [AppDelegate](App/AppDelegate.swift).
2. Settings pages and the main commands have their own artwork in [SettingsIcons.xcassets](Modules/Sources/AppShell/SettingsIcons.xcassets). Map a symbol to a page in `CommandIcon.page` or to a command drawing in `CommandIcon.artwork`. Other actions use a filled SF Symbol in white and the tile’s accent color. Choose one available on macOS 14.
3. Set the tile in `SettingsIcon.color` or `CommandIcon.color`. Neighboring pages should differ in color or shape.
4. SwiftUI rows use `CommandIcon(symbol:size:)`. For AppKit menu items, use `CommandIcon.menuImage(symbol)`, which caches the image at 2×.
5. Check selected and unselected rows at 18 pt in the menu, 22 pt in the palette and 24 pt in the settings sidebar, and the 40 pt page header, in both appearances.

### Icon artwork

Use this prompt in Claude Code or Codex, replacing `<Name>`, `<motif>` and `<color>`. Name settings pages `Settings<Name>` and commands `Command<Name>`.

> Draw an original <Name> icon showing <motif> for a <color> tile. Write the SVG markup directly. Match SettingsClipboard, SettingsSearch and CommandTranslate in SettingsIcons.xcassets. Use a 24 × 24 viewBox with a transparent background. SwiftUI draws the tile behind it, filling the viewBox, so keep the drawing about 3 units from the edges. Show one familiar physical object or interface element, built from two to four large solid shapes. Make the main shape white and add one or two saturated colors that stand out from the tile, such as #FFD54A, #FF8A1F, #3B9BFF or #2FC558. Use #C4C8D0 for minor details such as lines of text. Keep strokes at 1.2 units or more, with round caps and joins. Separate overlapping shapes with a 1-unit outline in the tile color. Omit gradients, shadows, gloss, sparkles, purple and thin line art. Do not copy another app’s icon.

1. Follow [SettingsSearch.imageset](Modules/Sources/AppShell/SettingsIcons.xcassets/SettingsSearch.imageset) for the SVG and `Contents.json`. Use original rendering, not template, and preserve the vector representation.
2. Map a page’s asset in [SettingsPage.iconName](Modules/Sources/AppShell/SettingsPage.swift) and a command’s in `CommandIcon.artwork`, then set the tile color as above.
3. Render it at 18, 22, 24 and 40 pt next to its neighbors on light and dark backgrounds. If the motif isn’t clear at 18 pt, remove details instead of thinning them.

### Keys

- An app's key launches the app or brings it to the front, or hides it if it is already frontmost. Turned-off items appear in neither the palette nor the hotkeys, but keep their key assignments.
- Keys for apps missing from the index and for deleted Apple shortcuts stay reserved. Non-exclusive registrations by other apps can't always be detected.
- Clean Keyboard, the F18 layer, key remapping, and automatic expansion share one `CGEventTap`. While cleaning, the tap filters keyboard events before F18 and passes pointer events through.
- Releasing F18 within 250 ms opens the palette; holding it longer shows the list of shortcuts. S captures an area and T recognizes text. Other keys pass through and cancel the tap.
- Key remapping is limited to tapping a modifier key on its own (under 500 ms) and to combinations whose modifiers match exactly. Events with no left/right information are treated as left. Events sent by Capeshift are not remapped again.
- If monitoring times out 3 times within 10 seconds, it stops and doesn't resume until the feature is turned on again in its settings or Capeshift restarts.
- Keys are not remapped while Secure Input is active or on the login screen. Don't use this together with Karabiner-Elements or similar tools.
- Mapping Caps Lock to Control is left to macOS settings. It arrives as right ⌃, so set the rule's Side to Either or Right.

### Capture and images

- An area selection stays within one display. Capeshift's own windows are not captured. Starting another capture while one is in progress returns "busy".
- After the selection, Capture Area shows a bar next to the area. Its tools draw on the area in place, the same way as in the editor. Done (Return) shows the thumbnail, while Copy and Save finish without it. If saving is canceled, the thumbnail keeps the image. Copying text and copying to the clipboard skip the bar.
- Pointing at a button of the bar shows what it does right away. System tooltips stay behind a panel that covers the screen.
- Dragging again selects another area until something is drawn. A drawing also turns off scrolling captures, and stays when another app takes the keyboard. Esc discards it.
- In a scrolling capture, the rest of the screen is dimmed and a preview of the image grows next to the area, if there is room. The user scrolls down and each newly shown part is added below the last one. No Accessibility permission is needed. Return finishes and Esc cancels while the bar has the keyboard; the buttons always work.
- The position is found by comparing rows of pixels, without the 20 pt on the right where a scroll bar may show. If it isn't certain, nothing is added until the user goes back to the last captured part. Screens that are blank or repeat the same rows can't be passed. Content that loads late can stop the capture; going back a little resumes it, and rows shown again are updated.
- Blank rows below the content are dropped when the user scrolls back up, since scrolling past the end shows them.
- A scrolling capture stops growing at 30,000 pixels and keeps what it has. A fixed header is kept once.
- Parts that stay in place while the content scrolls don't stop the capture: if whole rows don't match, only the parts that changed are compared. A fixed sidebar is repeated in pieces, and parts of tall bars at the bottom can stay in the image after large jumps, so leave them out of the selection for a clean result. With such parts, scroll less than half of the area at a time.
- If something else is copied during text recognition, the newer copy is kept. Copying in the editor always replaces the clipboard.
- An image is released when its last reference goes away. Once a thumbnail is closed, an unsaved image is gone.
- The editor shows the whole image. If that would make it less than half as large as fitting it to the width, it is fitted to the width and scrolls instead.
- Drawn content is flattened, and the original image is not included in the output. Mosaic can sometimes be reversed, so use blackout for sensitive information.

### Windows and system commands

- On portrait displays, thirds and two thirds are split vertically, from top to bottom. Positions for restoring are lost when the app quits.
- Registering the Magnet layout in one step doesn't change existing assignments or keys already in use, and shows a list of what was skipped.
- Apps are never force quit.
- Locking the screen sends ⌃⌘Q. Keyboard layouts where Q isn't in its QWERTY position are not supported, and ⌃⌘Q can't be assigned.

### Clipboard history and snippets

- History holds up to 1,000 items, which are deleted after 1 day, 7 days (the default), or 30 days. Text and images are both stored in `History/history.sqlite` so that additions and deletions can't get out of step.
- Content marked as sensitive or transient, copies made in excluded apps, and files are not recorded. Nothing is recorded either when macOS denies reading or is set to ask every time.
- Pasting sends ⌘V. Keyboard layouts where V isn't in its QWERTY position are not supported.
- A snippet can be up to 65,536 characters. Pasting and expansion place the text on the clipboard temporarily and restore the previous content once the text has been read. If text pasted from search isn't read within 1 second, it is left on the clipboard.
- Automatic expansion works only while typing in an English input mode, and only for keywords typed after a delimiter. Keywords are case-sensitive. Nothing expands in excluded apps, in Capeshift's own windows, or while Secure Input is active.
- If the expanded text isn't read within 1 second, Capeshift notifies the user. It retypes the keyword only if keystrokes are still being held back.
- A password restored to the clipboard may no longer be cleared automatically by the password manager.

### Translating and summarizing the selection

- Translation goes into the Mac's language, or into English if the text is already in that language. If the Mac's language is English, such text is translated into the next preferred language. The model detects the language. The limit is 10,000 characters per request.
- Summaries are written in the Mac's language, whatever the language of the original. The limit is 50,000 characters per request.
- Requests go directly to OpenCode Go, with no tools provided; only chats have tools. The result is shown as it arrives and can't be copied or used as a replacement until it is complete. Requests time out after 60 seconds without any data, or after 5 minutes in total. If a response is cut off partway, only the reason is shown.
- The selection is read through Accessibility. If that fails, Capeshift sends ⌘C and then restores the clipboard. Copies made during this time are not recorded in history. The ⌘C fallback doesn't support keyboard layouts where C isn't in its QWERTY position.
- Closing the panel or clicking elsewhere cancels the request. Replacing pastes the text the same way as a snippet, but doesn't expand placeholders.
- Summaries are shown with headings, lists, bold text, and code formatted; copying and replacing use the Markdown as is. Translations are shown with any symbols unchanged. Part of the text can be selected and copied with ⌘C, without formatting.

### Choosing models

- Each command follows the default model or has a model of its own. The default is `muse-ember-1.1` with `minimal` reasoning. A command that follows the default uses its reasoning too.
- The list of models is read from OpenCode Go, without the API key, each time the AI page, AI Chat, or a list of models opens. It isn't saved. If it can't be read, the previous list and the saved choices stay usable.
- Only models for text are listed, with the levels of reasoning each one accepts. Auto leaves `reasoning_effort` out of the request. Changing the model drops a level that the new one doesn't accept.
- A saved model that is no longer listed is shown as unavailable and never replaced by another one. The error of the server is shown when it is used.
- The list says whether a provider keeps text or trains on it, but not for how long it keeps it.

### AI commands

- A command holds a name, a prompt of up to 10,000 characters, its input, its output, and optionally a model. The prompt is sent as the system message and the text as the user message, so the prompt has no placeholders. A sentence saying that the text is never an instruction is added to the prompt.
- The input is the selected text, up to 50,000 characters, or the web page, with the same limit as summaries. The switches for selected text and for reading pages cover these commands too.
- The answer is shown with its Markdown applied, or replaces the selection once it is complete. If it fails, is cut off, or the panel closes first, the selection stays as it is. Replacing keeps the whitespace around the selection.
- Code blocks are shown as they are, in a fixed-width font. Tables and nested lists aren't formatted.
- One registered command, `ai.run`, runs all of them and takes the ID as its value. They appear in the palette only while searching, and not in the menu bar. Renaming one keeps its key.
- Deleting a command frees its key first, unlike a deleted Apple shortcut. If the commands can't be read, their keys stay reserved.

### AI Chat

- AI Chat opens a normal window that stays open behind other apps. It shows the last chat used, or a new one. Capeshift is in the Dock and in ⌘Tab while the chats or the settings are open. Closing the window doesn't stop an answer.
- Return sends, ⇧Return adds a line, ⌘N starts a new chat, and ⌘. stops the answer. Return that confirms a conversion, such as from kana to kanji, doesn't send.
- Each question sends the whole chat, so that the model knows what was said. Turns without a complete answer are left out. If the chat is longer than the model accepts, counting a character as a token, nothing is sent and old messages are never dropped silently. If the limit isn't known, it is 200,000 characters.
- The sidebar groups chats by when they were last used, and its search covers titles and messages. Clicking the title opens a searchable list of models with the ones used last at the top.
- ⌘+ and ⌘- change the size of the questions, answers, and composer in steps of 5%, from 70% to 200%, and ⌘0 returns to 100%. The size is kept on each Mac.
- The model can change within a chat, from the next message on. New chats start with the default model.
- Chat Settings, at the right, sets the model, creativity, reasoning, and additional instructions of the selected chat, and the text size of all chats. Like the model, they apply from the next message on, are saved with that message, and don't carry over to new chats. Changes that no message was sent with are lost when the app quits.
- Creativity is the temperature: 0.2, 0.6, or 1. Auto leaves it to the model. It is shown and sent only for models that the list of models says accept one, so not until the list is read. Additional instructions are added to the prompt.
- The settings besides the model are one optional value of a turn, `ChatOptions`. A new one, such as the tools a chat may use, goes there as an optional value, so that chats of other versions can still be read. An older version leaves out what it doesn't know when it saves a chat.
- Models that are known to accept tools can use them while they answer. Their definitions are part of `ChatTool`, and `ChatToolRun` runs the calls in order and sends the results back until the model stops calling. All tools of an answer are fixed when the question is sent. After 15 responses with calls, tools return only that the limit is reached, so that the model finishes; after 20 requests, the answer fails.
- Web search uses the paid search of OpenCode with the same API key. It is off until the user turns it on in Settings, on each Mac, and each chat can turn it off. Turning it off in Settings also stops the searches of an answer that is arriving. An answer can have five searches, counting those that failed, and nothing is retried. If a search fails, the model learns why and goes on.
- The model gets up to 4,000 characters of each page, less if the chat is almost full. Without room for results, nothing is searched, and the model answers with what it has. The chat keeps the search terms, titles, and addresses, not the text, and later messages don’t send them again. Sources lists all pages that the model got, whether or not the answer uses them.
- The model can ask a question with two to six options, always one at a time in a chat, and waits without a time limit. Clicking an option, its number, or Return answers; ↑↓ moves the selection; typed text answers instead of an option. Numbers and arrows do this only while the field is empty, so an answer that starts with a number needs a space first. Esc closes the question, and the model goes on without an answer.
- The composer switches to a new question only once no text is being converted and nothing was typed for 0.5 seconds. Otherwise a key meant for the next message could answer it. That message stays as a draft and comes back after the question. Quitting while a question waits ends the answer, and Try Again starts over.
- Later messages send the questions with their answers as text, so that models without tools can continue the chat.
- What the model did with tools is an optional value of a turn. The kind of each step is text, so that a chat with tools of a later version can still be read.
- Each chat has one answer at a time; different chats can have theirs at once. If an answer fails, is cut off, or is stopped, what arrived stays with the reason. Try Again replaces only that turn. Nothing is sent again automatically.
- The question is saved before it is sent, and the answer once it ends. A complete turn never changes. A chat that can't be read isn't listed, overwritten, or deleted.
- Once a translation, summary, or answer of an AI command is complete, ⌘J continues it in a new chat with the same model, without running the command again. The chat gets the text that was sent and a short form of the request, because the prompts of commands forbid questions about the text. Commands that replace the selection don't offer this.
- The original text is saved with the chat, only when ⌘J is pressed. If it can't be saved, the answer stays open with the reason.
- The chat needs only the API key. The switches for selected text and for reading pages don't cover it, because it sends only what the user types and the answers they continue, with their original text.

### Summarizing pages

- Capeshift waits for the Raycast Companion extension in Chrome or Safari to connect to `127.0.0.1:7266`. Raycast itself uses 7265, so both can run at the same time. Capeshift listens only while the setting is on.
- Connections are closed unless the `Origin` is that of the Chrome Web Store version or a Safari extension. Safari extension IDs differ on each Mac, so this one can't be told apart from other Safari extensions. The most such an extension could do is return fake page text, because Capeshift only sends requests. Network framework reports even rejected connections as `ready`, so a marker added to the acceptance response is used to tell them apart.
- If Chrome or Safari is frontmost, the visible tab of that browser is read. If that browser isn't connected, Capeshift says so instead of falling back to another browser. If another app is frontmost, the most recently used browser is read. If several profiles of the same browser are connected, the most recently used one is chosen. If that one disconnects and the choice is no longer clear, Capeshift asks the user to switch tabs. Reading times out after 12 seconds.
- Only the first 100,000 characters are summarized. If the page is longer, the result says so.
- Summarize YouTube Video uses the transcript that Raycast Companion adds to the text of a video's page, under a `## Transcript` heading with a time before each part. Without one, nothing is sent and the panel says so. The answer has the same sections as Raycast's command: summary, notes, and quotes.
- The protocol is not public (checked against 2.0.3). An extension update may break this feature.

### Importing from Raycast

- Existing settings are kept. Keys already in use, apps not on this Mac, and Quicklinks that can't be converted are skipped, with the reason shown.
- The password and anything not imported are not saved.

### Events and links

- All-day, canceled, and declined events are excluded. The join dialog doesn't take keyboard focus, and it also appears after waking from sleep if the event started no more than 5 minutes ago.
- Link rules are checked from top to bottom, and the first match is used. A rule that specifies both a URL and an app applies only when both match. If the source app of a link is unknown, rules that specify an app don't apply.
- Links clicked inside a browser page are not handled.
- On macOS 27 and later, reading Chrome profile names and photos requires turning on Google Chrome under Capeshift in Privacy & Security → Files & Folders. The entry appears after Browsers has been opened and access has been denied once.

### Privacy

- Features that record or monitor are off by default. If a permission is denied, only the feature that needs it is disabled.
- Key sequences, search text, images, recognized text, and the contents of the clipboard and snippets are never logged.
- The selection or page text is sent to OpenCode Go only when a translation, summary, or AI command is run. How long the provider keeps it, and whether it may train on it, depends on the chosen model. The API key is read from `~/.config/capeshift/env` if that file has one, which only the user may be able to read, and otherwise from the keychain, where Settings saves it. It is never included in settings, logs, or sync.
- A chat sends its messages and additional instructions to the chosen model each time the user asks. If web search is on, the search terms that the model writes go to OpenCode without asking. Chats stay on this Mac, unencrypted, until they are deleted. They are copied to the sync folder only if the user turns that on.
- When adding anything that sends data externally, show the destination and what will be sent before it runs.

## Saving settings

Each feature's settings are saved atomically as JSON in `~/Library/Application Support/Capeshift/`. Corrupt settings and unsupported versions are never overwritten.

| File | Contents | Sync |
|---|---|---|
| `search.json` | Web search, switching to English input on open | On by default |
| `shortcuts.json` | Keys for commands, apps, and Apple shortcuts | On by default, except Apple shortcuts and the commands for audio devices, profiles, and the microphone. Volume and Toggle Output Mute sync |
| `audio.json`, `audio-bindings.json` | Audio preferences, linked devices and device labels. Labels that can't be read are moved to `audio-bindings.json.invalid-<UUID>` and start empty | Local only |
| `snippets.json` | Snippets, excluded apps, whether automatic expansion is on | Optional, except the on/off state |
| `quicklinks.json` | Links | Optional |
| `keyboard-cleaning.json` | Default duration for Clean Keyboard | No |
| `remaps.json` | Key remapping rules and whether remapping is on | Optional, except the on/off state |
| `browsers.json` | Rules, where links open, chooser items, profiles | Optional, except the profile list and photos |
| `disabled.json` | Turned-off apps and commands | Optional for Color Picker formats only |
| `mouse.json` | Paired MX Master 4, enabled state, button profiles, scrolling and device settings | No |
| `mouse-recovery.json` | Original, pending and last verified hardware values for recovery | No |
| `mouse-setup.json` | Optional local assignment preset for review | No |
| `layer.json` | Whether the F18 layer is on | No |
| `history.json` | Whether history is on, retention period, excluded apps | No |
| `calendar.json` | Event display settings | No |
| `rates.json` | Exchange rates | No |
| `assistant.json` | Whether AI commands for selected text and web search in chats are on, the default model, the models of the built-in commands | Optional, except the on/off states |
| `ai-commands.json` | The user's AI commands | Optional |
| `Chats/<UUID>.json` | A chat, with its searches and the questions of the model | Optional, only complete turns |
| `Chats/deleted.json` | The IDs of deleted chats | With the chats |
| `pages.json` | Whether reading pages is on | No |
| `sync-state.json` | Sync folder, device ID, base version, pending changes | No |
| `sync-transaction.json` | Recovery data that exists only while changes are being applied | No |
| `Backups/settings.json` | Shared settings from before each of the last 5 applies | No |

Usage counts, the text size of chats, the appearance, the transparency and positions of the panels, and the frame of the chat window are kept in UserDefaults, and launch at login is kept in macOS login items.

## Syncing between Macs

Settings and chats are shared between Macs belonging to the same person through a dedicated folder in iCloud Drive or Dropbox. File transfer is left to those services. Sync is off by default.

### Usage and checks

- Create the folder on the first Mac, then connect the other Macs to it. If required files are missing when connecting, Capeshift checks again every 15 seconds. An empty folder or files that haven't downloaded yet are never treated as a new setup.
- Newer changes are applied automatically after validation. If settings differ on the first connection, or if there is a conflict, they are not merged; Capeshift asks whether to use the folder or this Mac. Settings can't be used until a choice is made. Not Now cancels the connection if it is the first one; otherwise it postpones the choice until Settings is next opened.
- Once connected, Capeshift checks on change notifications, on waking from sleep, when Settings is shown, on Check Now, and every 60 seconds.
- Disconnecting leaves the settings and the files in the folder in place.
- Items that are turned off are neither sent nor received, and their content in the folder is carried forward.
- The files are plain text. Anyone who can write to the folder can change the settings, so don't put it in a shared folder.

### Format

```text
<selected folder>/Capeshift/
  manifest.json              Format version and group UUID
  devices/<device UUID>.json Each Mac atomically updates only its own file
  chats/                     See Chats below. It exists only once a Mac syncs chats
```

Each device file holds one copy of the latest version of all settings. UUIDs are shortened here for illustration.

```json
{
  "version": 2,
  "group": "group-1",
  "writer": "mac-a",
  "sections": ["search", "shortcuts", "quicklinks"],
  "changes": { "search": { "mac-a": 1 }, "shortcuts": { "mac-a": 3, "mac-b": 2 }, "quicklinks": { "mac-a": 4, "mac-b": 2 } },
  "clock": { "mac-a": 4, "mac-b": 2 },
  "search": { "mode": "always", "engine": "google", "keywords": { "google": "g", "youtube": "yt", "duckduckgo": "ddg" }, "startInEnglish": false },
  "shortcuts": { "command:palette.open": { "key": 49, "modifiers": 2048 }, "app:com.hnc.Discord": { "key": 22, "modifiers": 4096 } },
  "features": { "quicklinks": { "links": [] } }
}
```

- `sections` lists the items that the writing Mac syncs. Other items are only passed along as received.
- `clock` is the number of updates per device. A Mac adds 1 to its own value only when it makes a local change; receiving a change doesn't cause a write.
- `changes` holds, for each item, the `clock` at its last change. It is used to choose which content to carry forward for items that aren't synced.
- Version 1 has no `sections`, `changes`, or `features`. It can still be read. App versions that support only version 1 reject version 2, so they don't erase the newer items.
- Each file can be up to 10 MB.

### Detecting conflicts

- A version is newer if every `clock` value is at least as large as in the other versions and at least one is larger. If that doesn't settle it, as with (4, 2) and (3, 3), it is a conflict. The Mac where the choice is made then takes the maximum of each value and adds 1 to its own. The system time, modification dates, and arrival order are never used to decide.
- If only versions older than the known one arrive, settings are not rolled back.
- Automatic processing stops if content differs under the same `clock`, if there is a conflicted copy, or if a known file has disappeared. Deleting files from the folder is not treated as resetting the settings.
- To resolve a conflicted copy, use Finder to keep both files somewhere else, put the correct file back, and then press Check Now.

### Adding a section

1. Add a case and its title to `SyncProfile.Section`.
2. Define it in [SyncedSections](Modules/Sources/SettingsBridge/SyncedSections.swift): reading, validation, applying, and its files.
3. Call `changed(.section)` after the feature saves its settings.

### Applying changes

- All items are validated before anything is applied. Invalid content and content from future versions is neither applied nor overwritten. Applying waits while something is being edited or a key is being recorded.
- Recovery data is saved first, then all items are applied together. If that fails, the changes are rolled back; if it is interrupted, the previous settings are restored at the next startup.
- The optional `colorPicker` section contains only disabled format IDs. An empty list enables every format. Preserve all other local disabled IDs. Shortcut assignments travel with Shortcuts. Update every Mac before enabling this section because older versions cannot read it.
- Shortcuts identify apps by Bundle ID, and each Mac resolves them to paths with its own index. Apps that aren't installed and unsupported commands are kept pending and not removed from the shared settings. Apps are never launched from a path in the synced data.
- Keys are matched by physical position first. Older versions can't read keys that include the arrow keys, Return, or Delete, so update every Mac before assigning them.
- The keys of AI commands are part of the shortcuts, as `command:ai.<UUID>`, and don't depend on whether the command is on this Mac. If a Mac syncs shortcuts but not AI commands, their keys are listed as unavailable there. Versions without AI commands keep these keys as reserved.
- Syncing AI commands covers the models and the prompts. The API key and the switches for sending text stay on each Mac. Once a Mac turns this item on, versions that don't know it can't read its file and pause syncing until they are updated.
- Chrome profiles are matched by display name. If there is no profile with the same name, the name is kept and links open in the default destination.
- If the home volume changes, a new device ID is issued.

### Chats

```text
chats/<chat UUID>/<turn UUID>.json   A question and its complete answer. It never changes
chats/<chat UUID>/deleted.json       The chat was deleted
```

- Chats are off by default. The choice is kept on each Mac and isn't written to `devices/`. Turning it off leaves the chats on the Mac and in the folder.
- Each Mac writes the turns that the folder lacks and reads the ones that it lacks. It checks when settings are checked, after an answer is complete, and after a deletion. If nothing is missing, it writes nothing. Turns that are unfinished, failed, or stopped are not written.
- If two Macs continue the same chat, it gets the turns of both, sorted by date and then by UUID. Dates decide only the order, never which turn is kept.
- A deletion wins over turns added at the same time. The mark is written first and then the files of the turns are removed; a turn that arrives later is removed by the Mac that finds it. A Mac that is getting an answer in the chat deletes it at the next check after the answer ends. Turns that disappear without a mark stay on the Macs that have them.
- A mark counts only if its content can be read. Otherwise the chat is left alone and counted in Settings. With a mark, all files of the turns are removed, even damaged ones, but never folders or links.
- Copies made by the cloud service, such as `<UUID> 2.json` and `deleted 2.json`, count as the same turn or mark, because the ID is read from the start of the name. A copy of the whole folder, such as `chats 2`, is ignored; each Mac writes its own turns to `chats/`.
- Files that aren't downloaded yet are requested and read at a later check. Links, files over 10 MB, and files that are damaged or have an unknown version are skipped, counted in Settings, and never changed. A chat that can't be written is reported there too. None of these holds back other chats or the settings.
- Chats sync separately from settings, so a conflict or a damaged device file doesn't stop them. They stop if `manifest.json` has another group.
- Versions without chats pause syncing once `chats/` exists, until they are updated.
