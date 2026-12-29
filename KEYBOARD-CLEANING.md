# Clean Keyboard

Implemented for Capeshift on macOS 14+. Suppress ordinary typing across the current session while the user wipes a keyboard. Keep a visible countdown and a clickable way out. This is a convenience feature. Use **Lock Screen** for privacy.

## Verification status

On macOS 27.3.1 a local test harness used the built Input and AppShell modules to start two sessions with the session tap. An AppKit click on the non-key countdown panel ended the first. Invoking the menu item ended the second. Both reported idle. Unit tests cover event filtering and expiry with a simulated clock. Hardware input, full-screen Spaces, older macOS versions and lifecycle interruptions still need manual trials.

## Reference and scope

The [Raycast extension](https://www.raycast.com/ike-gg/clean-keyboard) exposes one Lock Keyboard command. Its [picker](https://github.com/raycast/extensions/blob/main/extensions/clean-keyboard/src/clean-keyboard.tsx) and [preferences](https://github.com/raycast/extensions/blob/main/extensions/clean-keyboard/package.json) support asking each time or starting immediately with a chosen duration. The [Swift handler](https://github.com/raycast/extensions/blob/main/extensions/clean-keyboard/swift/MyExecutable/Sources/SwiftAPIKeyboard.swift) uses a HID tap, a deadline and a watchdog. Keyboard-only mode filters key down and up. Click locking adds modifier, click and drag events.

| Capability | Capeshift first release | Reason |
|---|---|---|
| 15 s, 30 s, 1 min, 2 min, 5 min | Include all five, ask each time by default | Bound the wait even if manual release fails |
| 1 h, 24 h, Forever, AI-supplied durations | Defer | Longer sessions need a separate recovery decision |
| Control-U and automatic release | Include both, add a button and menu action | Allow early release without typing |
| Optional click and drag lock | Defer | Removes the pointer escape route. Raycast requires Touch ID, Accessibility and Input Monitoring, with Command gestures for recovery |
| Optional function row on macOS 26+ | Defer | Raycast's [utility](https://github.com/raycast/extensions/blob/main/extensions/clean-keyboard/src/lib/utils.ts) changes global fnState and calls activateSettings inside a private framework. A crash can leave the setting changed |

## Interaction

**Mouse-only release is required.** A single primary click on **Resume Keyboard** in the countdown panel must resume typing immediately, even when another app is active. Accept the first click without a focus click. Provide the same action in the Capeshift menu bar menu. Neither path may require a keystroke, authentication or confirmation. Preserve both paths in any future change to mouse handling.

1. Run **Clean Keyboard…** from the palette, System menu group or an assigned shortcut. Search aliases include “lock keyboard”, “clean”, “キーボード掃除”, “キーボードロック” and “清掃”. Leave **Lock Screen** unchanged. No default binding.
2. In **Always Ask**, present five durations in ascending order with 1 minute initially selected. Return or a click chooses one. Escape or dismissal cancels. Show “Mouse stays active. Fn, media keys and Touch ID may still work.” Settings → Keyboard → Clean Keyboard offers Always Ask and the same five durations. A fixed choice skips the picker. Save only that choice locally via Store, defaulting to Always Ask on invalid data.
3. Close the picker and restore focus. Show “Release all keys to start” until the trigger and modifiers are up. Cancel after 3 seconds if keys remain down. Allow cancellation by pointer throughout. Start counting only when the worker confirms filtering.
4. Show a small nonactivating floating panel on the invoking display, visible across Spaces including full screen. Example at 42 seconds remaining, **Keyboard paused · 0:42** with **Resume Keyboard** and “⌃U” beside it. Give the button an accessibility label, announce start and end once, and avoid announcing each tick. Keep **Resume Keyboard** available in the menu even if the command becomes disabled. A second invocation reveals the panel without extending the session.
5. On expiry, click or ⌃U, remove the panel and show “Keyboard resumed”. On unexpected interruption show “Keyboard resumed early” with the reason. Never silently restart. Do not claim to block power, Touch ID, Fn, media controls, system gestures or modifier effects on mouse clicks. All keyboards feeding the session are affected.

## Integration

- **CapeshiftApp** registers one no-input Action with ID `keyboard.clean`, group System, following the Process Manager pattern. Use the existing catalog, disabled IDs, menu grouping and shortcut assignment. Finish the Action after startup or cancellation. The session outlives the palette and command task. Wire the settings view beside RemapSettings and LayerSettings. No new sync section, dependency, helper or CommandAPI type.
- **AppShell** owns picker, panel, menu and focus restoration. Pass durations and status through app-owned closures using plain values. Draw remaining seconds as the ceiling of the time until the worker's monotonic deadline. UI timers only redraw. Closing the active panel requests resume.
- **Input** owns the session in KeyMonitor and the filtering state in KeyWorker. Include a pending or active request in KeyConfiguration.needed so cleaning works with every other keyboard feature off. Use the existing head-insert session tap. [Apple documents](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)) that event masks may be reduced by permissions. Require Accessibility and verify tap creation, enabled state and effective keyboard coverage before confirming startup. Test actual coverage on supported systems before shipping.
- Reject startup during Secure Input, shortcut/remap recording or an in-flight snippet paste. Reuse the Accessibility settings route on missing access. A failed start leaves ordinary input alone. Prevent recording during a session. Keep the current rules, bindings and expansion settings editable without resetting the deadline.

## Worker transitions

Use a unique request ID in addition to the existing worker generation. Serialize transitions on the key run loop. Ignore stale acknowledgements, stops and timers. An ended request stays ended even if a queued configuration still contains its ID.

| State | Event | Effect |
|---|---|---|
| Idle | Valid request | Arm, check physical key state including keys already held before tap creation, pass releases through normally |
| Arming | All keys released and tap ready | Discard any pending expansion, cancel hints and modifier taps, balance outstanding remaps, reset the pipeline, set deadline and acknowledge |
| Arming | Cancel, timeout or failed preflight | Clear request and report cancellation or failure |
| Active | Keyboard event before deadline | Consume down, repeat, up and flagsChanged before KeyPipeline or text extraction. On a fresh physical U down with Control alone, consume it and resume |
| Active | Pointer or scroll | Pass unchanged without running expansion or layer logic |
| Active | Deadline, manual release or interruption | End once, cancel timer, clear request, notify UI and resume new presses immediately |
| Draining | Repeat or up for a consumed key | Drop only the matching tail. Forget on up or a fresh non-repeat down. Expire stale releases after five seconds without a matching repeat |

Track consumed key codes transiently, never text or event logs. Include the release of the unlock chord in cleanup. Do not swallow a release for a press delivered before arming. Reset expansion context without replaying held text. In particular, KeyWorker.clear() calls flush(), so use discard() before any reset that could post events. Include cleaning tails in draining even when the worker would otherwise shut down.

Carbon hotkeys, hold actions and diverted MX Master actions can bypass KeyPipeline. Gate HotKeys.receive and mouse shortcut/command dispatch while active, reset any hold token and cancel the corresponding hold UI. Recheck queued actions at delivery. Leave native pointer movement, clicks and scrolling usable. Suppress Capeshift-generated copy, paste and cursor events at their send sites because they post downstream of the tap.

## Recovery and verification

Use a worker timer plus a deadline check before filtering each event. A stalled main thread must never extend suppression. Abort on the first tap disablement, then apply TimeoutWindow only to normal monitoring. On sleep, session resignation, display change, loss of trust, Secure Input or shutdown, cancel pending and active requests. Check trust and Secure Input periodically even without key traffic. If the worker stops responding, an independent watchdog disables the affected tap and invalidates that session. It pauses other keyboard features until they are manually re-enabled in Settings. Never wait for the main queue from the tap. No state to restore after relaunch.

Before release, verify the session tap with a signed app on macOS 14 and 26. Check ordinary typing, ⌘Tab, ⌘Space, volume, Caps Lock, input-source changes, Control-click and Secure Input. Record exceptions. If ordinary typing or common shortcuts leak, resolve coverage before shipping. Do not silently switch to a privileged helper.

Use the existing [KeyTests](Modules/Tests/CapeshiftTests/KeyTests.swift) with synthetic events and an injected clock to cover trigger release, exact deadline without UI ticks, ⌃U repeats, held keys across expiry, cancellation during startup, stale request IDs and the first tap timeout. Confirm no expansion replay or F18 action and normal remapping on the next fresh press.

Test each mouse-only path in a separate session. Leave another app in front and do not touch the keyboard after starting. Click **Resume Keyboard** once in the panel, then in a new session choose it from the menu bar with the panel out of view. Verify the countdown disappears immediately and the next keystroke reaches the front app. Repeat with a trackpad and an external mouse.

For manual acceptance, start with every keyboard feature off, then repeat with F18, remapping, expansion, a Carbon shortcut and a mouse assignment enabled. Check built-in and USB keyboards, permission denial, a password field, Space changes, panel and menu release, sleep/wake, user switching, a stalled UI and forced quit. Verify no stuck modifiers, no automatic restart, no changes to global keyboard settings and no input retained.
