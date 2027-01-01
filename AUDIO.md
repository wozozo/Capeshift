# Audio switching and microphone controls

Proposal for Capeshift on macOS 14+, inspired by [Ears](https://retina.studio/ears/). The first release lets someone move a call to headphones, keep a USB microphone selected and mute that microphone without leaving the call. Use the existing palette, menu bar and shortcut recorder. No new external libraries, audio capture, virtual driver or background helper.

## Implementation status

Phase 1 includes device search and pickers, shortcuts, mouse commands and default input mute. The app listens for changes to the device list and defaults, refreshes on wake and verifies switches by polling for up to two seconds. Device shortcut labels are cached locally in `audio-bindings`. Duplicate names get a number within their transport and direction. Settings → Audio includes favorites, immediate or staged switching, linked pairs, notifications, speech and shortcut recording. Core Audio related devices with exactly one matching input get a stable pair ID derived from the two routes. Users can save other combinations manually. Phases 2 and 3 add nicknames, per-direction default levels, editable profiles, menu bar access and session-only hold modes. Automatic connection is deferred. Hold transitions and profile rollback have automated coverage using simulated devices. Physical keyboard timing, Bluetooth changes and end-to-end mute during a call still need verification. The sections below describe the target behavior.

The existing `system.mute` binding controls speakers. Its label is “Toggle Output Mute” with “Toggle Mute” retained as a search alias. All microphone controls name the **default input**. An app can use another input or maintain its own mute state.

## Choosing a device

- **Switch Audio Output** and **Switch Audio Input** open the palette filtered to one direction. The menu bar’s Audio submenu offers the same commands, microphone toggle and saved profiles. No default shortcuts. Keep the app in its usual menu bar mode.
- **Switch Audio Devices** opens a small panel. Linked pairs are large rows at the top, because most switches go to one of them, with outputs and inputs below. Keys choose: ⌘1–9 for pairs, 1–9 for outputs and A–I for inputs. Devices are listed by favorites, then name, so that a key keeps its device after a switch. Close the panel on success. On failure keep it open with the reason, or show a notice if it was already closed. Setup stays in Settings → Audio.
- In the filtered palette, show the current device first, then favorites, then other connected devices by name. Show a checkmark and “Current”, direction, transport and enough detail to distinguish duplicate names. Use a local nickname when necessary. Search within the list, move with ↑/↓ and press Return to apply. Escape closes without changes. Respect marked text during Japanese input. Restore focus to the original app.
- Refresh in place on connection changes. Keep selection by ID. If the selected device vanishes, clear selection and require a new choice before Return. An empty list explains that no eligible device is connected. Report the verified result through the existing HUD.
- Normal search also accepts device and profile names, e.g. “AirPods · Output” and “AirPods · Input”. Group under Audio so an empty search stays clean. Keep ordinary ranking and keyword precedence. Show connected devices only here. Disconnected favorites remain visible in Settings with their bindings.
- Change the macOS default for the requested direction only. Leave the separate sound effects output alone. Re-read both defaults after a change. If macOS also changed the other direction, report the resulting pair. Never silently switch back on reconnect.

## Settings → Audio

**Devices** lists inputs and outputs with current state, favorite, nickname and optional default level per direction. Disable unsupported controls with a reason. A blank level means leave it alone. Apply a saved level only on an explicit Capeshift selection, including reselecting the current device. Never adjust volume just because the Mac wakes, Settings opens or another app changes the default. Setting a level must never implicitly unmute a microphone.

**Profiles** has a name, output, input and optional levels. Each direction can be “Keep current”, which also leaves its level unchanged. Require at least one device. Validate a unique, nonempty trimmed name and integer levels from 0 to 100. A profile level overrides a device default. Editing and saving make no hardware changes. **Apply** uses the same command as search. Show the resulting level for each device and flag unsupported saved levels before applying. Show missing devices inline and let the user replace them explicitly.

| Example | Output | Input | Result |
|---|---|---|---|
| Meeting | AirPods, 35% | USB Microphone | Set headphones first, then verify the USB input |
| Desk | Studio Display | Keep current | Apply the display's saved level if present |

**Microphone** shows the current input name and a verified Muted, Live, Unknown or Unavailable state. Offer a toggle and a choice of hold modes. Show a persistent menu bar indication while a hold mode is armed, including a text equivalent for VoiceOver. Explain that the meeting app may select another mic. Never infer mute from zero gain or a failed read.

**Feedback** always confirms explicit switches, defers confirmations while errors are visible and offers optional HUD and spoken announcements for external device changes, with HUD on and speech off initially. Coalesce a profile's intermediate changes into one final announcement. Suppress the initial enumeration and duplicate events. Always show errors. Mute and unmute actions never trigger speech.

## Implementation boundaries

Keep Core Audio access and the feature settings view in Audio, including the speaker commands, whose IDs still start with `system.`. All of them share AudioControl for direction-aware device access. Existing speaker commands preserve their volume steps and unmute behavior. AppShell owns palette presentation and menu rendering. CapeshiftApp connects them, saves settings and supplies candidates. Input handles key events. Keep Core Audio types out of CommandAPI and feature IDs out of Runtime.

| Registered action | Input | Entry point |
|---|---|---|
| `audio.chooseOutput`, `audio.chooseInput` | none | Present the filtered palette through an injected callback |
| `audio.settings` | none | Present the switcher panel through an injected callback. The ID is from when it opened the settings |
| `audio.toggleInputMute` | none | Toggle and verify the current input's mute property |
| `audio.setOutput`, `audio.setInput` | text | Resolve a saved or connected device by UID |
| `audio.applyProfile` | text | Resolve the pair by its stable ID |

Register actions once. Hide the three text handlers from the bare catalog and explicitly allow shortcuts on their populated descriptors. Give each Candidate a separate stable ID, e.g. `audio.output.<base64url-encoded UID>`, `audio.input.<base64url-encoded UID>` or `audio.profile.<UUID>`. Keep its descriptor ID equal to the handler ID. Resolve values against the latest snapshot on execution. Renaming never changes identity.

- Feed candidates to Launcher alongside Apple shortcuts and AI commands. Add a scoped list to Palette with an injected source of rows, separate from normal query parsing. Reset scope on dismissal. Pass the original Invocation through selection.
- Include connected, saved and previously bound targets in shortcutTargets. Refresh HotKeys.updateTargets on inventory and profile changes. Preserve missing bindings and report “Device disconnected” on invocation. Never match by display name. Offer to remove a profile's bindings on deletion and keep unresolved references visibly unavailable.
- MouseSettings and the callback of MouseController in CapeshiftApp share `HotKeys.canAssignToMouse`, which accepts enabled no-argument commands and fully bound audio candidates. It is checked again at execution. Keep arbitrary text actions excluded. The mouse sends a single command per press, so offer switching, profiles and toggle only.
- Store versioned preferences locally through Store under `audio`. Keep device UID, nickname, direction, favorite and optional level for saved devices. Profiles reference UIDs and have immutable UUIDs. Retain the last known labels of bound devices in `audio-bindings`. Never persist AudioDeviceID, live mute state or an active key press. Exclude every audio.* shortcut from sync routes, including the settings, picker and microphone commands. Loading invalid settings must leave existing output commands usable.

## Device changes and failures

Use one serial queue for hardware operations. Publish immutable snapshots on the main actor. Enumerate `kAudioHardwarePropertyDevices`, check liveness and whether each device can be the default for a direction. Resolve `kAudioDevicePropertyDeviceUID` afresh after hardware changes. Listen for device list and default input/output changes. Check liveness when enumerating devices and poll the armed microphone for mute changes. Rebuild after wake or an audio service restart. Ignore callbacks from older snapshots.

1. Resolve every requested UID and verify required properties before writing. Reject a missing target or explicitly requested unsupported level before changing either default. Use the existing virtual main volume where writable and the direction-specific main mute property. Do not approximate mute by setting gain to zero.
2. Snapshot affected defaults and levels. Serialize requests and reject overlapping profile applications as busy. Set output before input because a Bluetooth route change can alter the input. Observe changes and poll the UID after each step, with a two-second timeout per step. Never block the UI. Apply levels to the resolved devices and read back actual values, allowing hardware rounding. A brief interval at the device's previous level is possible.
3. Verify the final pair and levels. Core Audio has no atomic profile operation. On failure, undo completed writes in reverse order only if the same device is present and the value still matches this operation's write. Stop on external interference. Re-read and report actual defaults and any unrestored levels. Never restore an earlier unmuted state as part of rollback.
4. For a microphone toggle, read the current UID and mute state, check writability, write once and verify both UID and state. On a route change invalidate the result and show the new input's state. A route change during the toggle is reported as an error. An explicit warning that the new input is live is planned. Never claim that all meeting apps are muted.

## Hold modes

Use one dedicated shortcut with the existing conflict checks. Extend HotKeys to handle Carbon press and release for this registration only. Keep ordinary shortcuts press-only. Hold modes require explicit arming per session and a verified writable input. They are mutually exclusive.

| Mode | Arm | First press | Matching release |
|---|---|---|---|
| Push to Talk | Mute and verify | Unmute the armed UID | Mute and verify |
| Push to Mute | Verify mute control | Save current state, mute and verify | Restore the pre-press state only if still owned |

Track UID, registration generation and press token. Ignore repeats and stale releases. Serialize transitions, prioritizing a pending release over any late unmute. Disable competing microphone toggles while armed. Disarm before any route change, since changing output may also switch input. On sleep, lock, shortcut changes, lost registration, external mute changes, device loss or quit, cancel the hold. Attempt to mute an input opened by Push to Talk if still reachable. Never automatically unmute on cancellation. Require explicit rearming. Coordinate normal termination with the existing mouse cleanup.

On a physical modifier release, mute immediately in Push to Talk and keep the session armed. In Push to Mute wait for the matching key release before restoring live input. Warn on interruption. If this cannot work reliably, keep Push to Talk unavailable. On any unverified mute, display a persistent warning with the affected device name. A crash or unplug can prevent cleanup. Never promise crash-proof mute or auto-arm on launch.

## Delivery and acceptance

1. **Switching and toggle.** Verify built-in, USB, Bluetooth already connected, output without volume control, duplicate names and unplug during selection. Test search, direct keyboard and mouse commands, focus restoration, existing output shortcuts and an app pinned to another input.
2. **Profiles and feedback.** With a fake device backend, cover preflight failure, delayed callbacks, partial rollback and external changes in the existing test suite. Check rename, restart, reconnect with a new device ID, sync isolation and one announcement per profile. Verify a real Bluetooth output plus USB input.
3. **Hold modes.** Exercise release during a pending write, key repeat, missed release, lock, sleep, quit and disconnect while talking. Confirm no stale event unmutes a different device. Verify the actual signal with a second call participant before release.
4. **Separate experiments.** For Bluetooth favorites, test [IOBluetoothDevice.openConnection()](https://developer.apple.com/documentation/iobluetooth/iobluetoothdevice/openconnection()) on paired devices. Require the matching Core Audio route to appear before offering automatic selection. A baseband connection alone is insufficient. Keep manual connection available. Defer CLI and AppleScript until the command interface is stable. Keep Dock integration out of the first release because the app normally runs without a Dock icon.
