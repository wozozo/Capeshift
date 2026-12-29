# Mouse settings and SteerMouse migration

Design for Capeshift on macOS 14+. The first target is an MX Master 4 on a Logi Bolt USB receiver. Success means the owner can quit SteerMouse, work in Chrome, Slack and other apps, and switch back without losing settings. Bluetooth, generic mice, chords, macros and a general SteerMouse importer are separate follow-ups.

## Implementation status

The first release implements local profiles, shortcut recording, commands, button identification, SmartShift, independent wheel tuning, hardware DPI, pointer acceleration and restoration. The setup preview reads a separately prepared local preset. It does not parse a SteerMouse database. The controller detects competing applications and leaves them running. When SteerMouse Manager quits it can leave the top button diverted. After the user releases that reservation, the session starts from native routing and restores native routing on exit.

The physical test used the Input module with output to applications suppressed. All six configurable buttons, both directions of both wheels and a pair of mode changes were observed. No matching native events appeared during active diversion. A second check read back 1050 → 1000 → 1050 DPI while comparing native settings, with threshold 17 and resistance 74%. On stop, the receiver reported the original 1000 DPI, threshold 16 and resistance 75%. The journal cleared and SteerMouse Manager resumed. Browser and Slack behavior, subjective motion, sleep and crash recovery still need full application trials. Smooth scrolling uses a fixed 60 Hz target.

## Settings → Mouse

This section describes the target. Not built yet: **Set up**, separate states for waiting for permission and disconnected (both show **Paused** or **Off** with the reason below), **Details** for threshold and resistance, a reason beside each unsupported choice, and diagnostics or a test on the Device page.

Put Mouse next to Keyboard. Keep the device name, connection state and enable switch visible. Start off. Offer **Set up** for an unconfigured device, **Restore and Stop Mouse Control** in the menu bar and a keyboard-accessible **Restore and stop** in Settings. Show the difference between connected, controlling, paused, waiting for permission, disconnected and restoration pending. Only show “Active” after verification.

- **Buttons** opens first. A profile picker starts on All Apps. Add an installed app by bundle ID. Show every effective assignment in a stable order with a small top and left-side drawing. Selecting a location focuses its row and vice versa. Label the isolated front button “Gesture” and the pressure pad “Haptic panel”. In Identify mode, highlight the next supported control without executing its assignment. Escape or 10 seconds exits. Keep primary and secondary clicks native and available to exit.
- Each row opens an action picker with Native, Do nothing, Record shortcut, Command, Back, Forward, Mission Control and Toggle wheel mode. Record a key code and modifiers using the existing shortcut recorder. Filter commands to invocable, enabled, no-argument actions and fully bound audio devices and profiles. Preserve missing targets with a warning. Show inherited values as “All Apps” and overrides as “This app”. **Use All Apps** deletes only that override. **Do nothing** consumes the press. **Native** returns control to the device where supported. Disable unsupported choices with a reason.
- **Wheel** shows the current mechanical mode as Ratchet / Free spin and a separate Auto-switch at speed setting. Put threshold and resistance under Details. Below, group vertical and thumb scrolling separately. Each has direction, speed, acceleration and a live scroll sample. **Pointer** has a target strip, speed and acceleration with a hold-to-compare native option. Label hardware DPI separately. Wheel mechanics and pointer controls are device-wide. Show an app picker only where scoped changes are supported.
- **Device** shows receiver, permissions, last error, retry, restore and a short on-device test. Keep protocol IDs in expandable diagnostics. Support VoiceOver names, keyboard navigation, visible focus and textual status. Never require a diagram or color to identify a control. Save on successful edit, offer Undo and show failure beside the control. Reset only the current section after confirmation.

The physical layout addresses identification errors (Sociomedia HIG 3, 5). Visible inherited values and scoped reset favor predictable edits over a shorter list (43, 45, 73). Advanced controls stay out of the common path (1, 40, 68).

## Migration fixture

Prepare these bindings in the setup editor for this Mac. Keep the personal profile out of the distributed app. Show a preview and let the user deselect rows. A clean install has no personal shortcuts. Keep the source settings untouched. No dependency on SteerMouse's private Core Data model.

| Physical input | All Apps | Google Chrome | Slack |
|---|---|---|---|
| Left / right | Native primary / secondary | inherit | inherit |
| Middle | Return | inherit | inherit |
| Back | Back | inherit | ⌘[ |
| Forward | Forward | inherit | ⌘] |
| Gesture | Do nothing | inherit | inherit |
| Haptic panel | Mission Control | ⌥Q | inherit |
| Top button | Toggle wheel mode | inherit | inherit |

Chrome is `com.google.Chrome`, Slack is `com.tinyspeck.slackmacgap`. Resolve exact bundle ID then All Apps then native. Resolve the target app and action on the down edge. Wait for release before changing diversion. If focus changed before dispatch, cancel pending key injection. Back/Forward must pass a navigation test in each target app. Prefer native back/forward when no app override exists. For Slack, send the recorded key codes for the active layout. Test Mission Control through the installed Mission Control app. A shortcut can also be assigned manually.

| Setting | Observed | Migration rule |
|---|---|---|
| Vertical wheel | Up → up, down → down, acceleration 0.3125, sensitivity −21 | Compare slow detents and fast flicks |
| Thumb wheel | Left → left, right → right, acceleration 0.3125, sensitivity 0 | Compare horizontal travel independently |
| Wheel | Smooth scrolling, leave mode unchanged | Preserve startup mode. Measured ratchet, threshold 16, torque 75% |
| Pointer | Acceleration 0.4, sensitivity 1800, no auto-move target | Preserve measured **1000 DPI**. Never write 1800 as DPI |

**Use SteerMouse Preset** in Vertical Wheel applies 130% speed, 0.3125 acceleration, no low-speed boost, smoothing, reversed direction and discrete events. Existing settings default to continuous events. Discrete output preserves fractional lines and uses the app’s line height. Horizontal events remain continuous. The MX Master 4 reports 15 counts per detent. In discrete smooth mode the vertical wheel averages eight high-resolution reports, starting from rest after a reversal or 200 ms idle. Isolated inputs retain a one-count minimum. Acceleration ramps up separately for the first eight reports and sustained motion. The 60 Hz output stage keeps fractional pixels and skips a second smoothing pass. Continuous and standard-resolution scrolling retain the time-based curve.

We replayed 22 unidirectional MX Master 4 gestures in NSScrollView, reconstructing SteerMouse events from recorded line, point and fixed-point deltas. Alternating gestures were used to tune and check the new curve. On the 11 check gestures at 16 points per line, median absolute distance error fell from 6.97% to 1.72% and maximum error from 41.53% to 10.38%. This compares travel on one recording, assuming equivalent HID and HID++ counts. It does not measure live app-specific behavior.

The SteerMouse numbers are reference labels, not calibrated coefficients. Before switching, record travel on a fixed test surface at low and high speeds, in both directions, with the same display scale and app. Compare medians of five repetitions per speed. Aim for ≤10% distance error and confirm subjective feel. If pointer or scrolling fails, label the migration partial and keep a one-click route back.

## Ownership and event flow

Follow [the module boundaries](DESIGN.md). No new library, driver, helper process or dependency between features.

- **Input** owns MousePreferences, the settings view, rule resolution and an isolated device session using IOKit. AppShell owns the menu placement, and SettingsPages in CapeshiftApp shows the page. CapeshiftApp wires settings storage, workspace activation snapshots, command dispatch and notices as it does for Remapper. SystemCommands owns Mission Control. Preserve Invocation, disabled commands and confirmations.
- One dedicated run loop per receiver owns the nonexclusive vendor HID handle, report buffer, serialized request queue and per-slot session generation. Match receiver, slot, feature index, function and software ID. Distinguish notifications and error packets, validate report lengths and reject stale replies. Never wait on the key event tap or main thread. Bound retries, wake a sleeping device by asking for movement and reread state before retrying any write.
- Use device-scoped HID++ notifications for diverted controls. Leave other devices, keyboard reports and standard clicks alone. Do not map every system-wide button number to this mouse. Keep a single owner per input. Never trigger the same action from HID++ and Quartz. Verify native events disappear on diversion. Reject a route that duplicates clicks.
- Feed pointer boundaries into the existing Input worker in order so a diverted click cancels pending modifier taps, layer taps and snippet context like a native click. Keep existing KeyMonitor timeout recovery. Capture commands asynchronously. Post a balanced key pair once per press downstream of the remapping tap. Do not post shortcuts while recording, locked, in Secure Input or without permission. Clear held state and release routes when suspended. Test with Karabiner virtual pointing present.
- Persist versioned `mouse.json` through Preferences, local only initially. Store enabled intent, device binding, default actions, sparse app overrides and independent tuning options. Validate snapshots before replacement. Preserve unknown versions and corrupted data. Use a stable paired-device identifier where available, otherwise require confirmation on ambiguous reconnect. Never persist feature indexes or assume slot 2. Keep restoration data separate, local and out of sync. A future optional sync section may share rules only.

## Device contract

Verified with the receiver 046d:c548, vendor usage page ff00, slot 2. Discover indexes by feature ID on every connection. See OpenLogi's [reporting](https://github.com/AprilNEA/OpenLogi/blob/6e55f3773c7e629d7a81d270532466c16395574d/crates/openlogi-hidpp/src/feature/reprog_controls.rs) and [SmartShift](https://github.com/AprilNEA/OpenLogi/blob/6e55f3773c7e629d7a81d270532466c16395574d/crates/openlogi-hidpp/src/feature/smartshift_enhanced.rs) for protocol reference.

| Feature | Handling and evidence |
|---|---|
| 1B04 reprogrammable controls | Enumerate capabilities. Temporary diversion only. Diff successive sets of pressed IDs to derive edges. Gesture 00C3, panel 01A0 and shift 00C4 produced down/up. Middle 0052, back 0053 and forward 0056 advertised diversion. Verify their edges and suppression with SteerMouse stopped. |
| 2111 SmartShift enhanced | Read current requested mode, threshold and force. Toggle 1 ↔ 2 once per down. Write zero for untouched fields. Serialize rapid toggles, verify requested mode and read back after timeout. Avoid toggling from transient free spin during a flick. |
| 2121 high-resolution wheel | Function 3 independently confirmed ratchet → free → ratchet at rest. Preserve all unrelated mode bits. Test diverted vertical reports before offering custom scrolling. |
| 2150 thumb wheel | Status readable. Verify diverted direction, resolution and native suppression separately. |
| 2201 adjustable DPI | Read 1000 DPI. Keep native until the user explicitly chooses a supported value. |

Start with native scrolling. For each verified diverted axis normalize deltas by measured resolution, preserve fractional remainder, estimate speed from monotonic timestamps and apply a bounded gain curve. Coalesce smooth pixel events at display cadence. Cancel residual motion on reversal, focus change, pause or disconnect. Validate horizontal scrolling, nested views and modifier zoom. If an axis is already diverted when control starts, nothing is changed and the conflict is reported. Reverting only that axis to native is planned.

Pointer tuning uses the receiver’s macOS pointer filter, so native motion and dragging retain their event source. Only enable overrides after checking every Bolt pairing slot and matching one mouse service by vendor, product, location and usage. No global defaults are written. Fine-tune macOS selects an acceleration index and normalizes input at 400 divided by the sensitivity multiplier. With SteerMouse active, the observed acceleration index was 26214 (0.4 in 16.16 fixed point) and resolution was 200, versus 45056 and 400 when stopped. The local preset uses 0.4 and 200% sensitivity for this measured configuration. These measurements do not establish a general conversion formula for SteerMouse.

Custom Curve supplies one parametric curve. The gain starts at one and increases with speed until the tangent at normalized speed eight. Zero strength gives linear movement. See [Apple’s filter implementation](https://github.com/apple-oss-distributions/IOHIDFamily/blob/main/IOHIDEventSystemPlugIns/IOHIDAccelerationAlgorithm.cpp). The service properties are implementation details of macOS. After a registry write, refresh the filter with a targeted hidutil property update. On compare or stop, restore only values still owned by this session. Discard obsolete service overrides when the service ID changes, keeping pending hardware restoration.

## Handoff and recovery

[MouseLifecycle](Modules/Sources/Input/Mouse/MouseLifecycle.swift) decides when a session starts and stops, without touching the hardware. It keeps the phase (idle, starting, active or stopping) and the reasons that hold control back:

| Reason | Ends when |
|---|---|
| Asleep, locked, or another user's session | The matching notification arrives. Control resumes only after all of them end |
| Another mouse utility, or no Accessibility permission | A check every 3 seconds or on an app switch finds it gone |
| Stopped by the user | The user starts control. Restoring the mouse goes on meanwhile |
| Failed for good | The Mac wakes or is unlocked, or the user presses Retry or stops control. Failures such as a disconnected receiver are retried every 3 seconds instead |

Stopping control keeps pending restoration active across reconnects. If the original mouse is permanently unavailable, stop control and use **Device → Discard Pending Restore**. This clears the local recovery record after confirmation. It cannot restore the lost device or undo changes on it. Button assignments remain available for another mouse.

A shared receiver suspends pointer tuning. A rejected DPI request falls back to the original sensor setting. Both show a warning while buttons and scrolling remain available, provided restoration succeeds. Transient receiver errors still trigger reconnection.

1. Preview rules while SteerMouse runs. Check nonexclusive device access, Accessibility for key posting and Input Monitoring if required by macOS. Run a read-only probe first. Show the failing step and a retry. Never terminate another utility.
2. Ask the user to disable SteerMouse control for this mouse. Recheck the manager, reporting flags and other owners. The earlier probe saw shift already diverted. Never adopt that state as the clean baseline. Refuse conflicting writes and leave editing available.
3. Snapshot clean device state and atomically journal intended changes before writing. Apply only changed controls, verify each readback, then mark active. On failure undo completed changes in reverse. For app-specific native routes change diversion only after release, fence late reports and fall back to native on transition failure.
4. On pause, quit or handoff, stop dispatch, cancel timers, release synthetic keys and restore owned settings. Compare current values to the last owned values before restoring. Preserve external changes and flag conflicts. Never reset the entire receiver. Clear the journal only after verification.
5. A crash cannot run cleanup. On restart or reconnect recover the same device first, including pending writes whose acknowledgement was lost. Re-probe before resuming. If absent, show pending recovery. Provide instructions to power-cycle, recheck and resume SteerMouse only once ownership is clear.

## Delivery gates

1. **Buttons and wheel mode.** With SteerMouse stopped, verify all rows above, one action per press, app switching while held, missing app, duplicate reports, rapid toggles and unchanged threshold/force. Check the actual Chrome ⌥Q recipient. Confirm quitting restores native behavior.
2. **Scrolling and pointer.** Run the comparison above, confirm no doubled motion and no changes to the trackpad or second mouse. Test sleep, receiver removal, reconnect to a different slot, revoked permission, crash during setup and switching back to SteerMouse. Keep unverified controls visibly unavailable.
3. **Replacement.** Use the three profiles for a normal work session with SteerMouse disabled. Require successful recovery and user acceptance of scrolling and pointer feel before recommending removal. Keep SteerMouse installed during trials.

[The tests](Modules/Tests/CapeshiftTests/MouseTests.swift) cover the lifecycle, rules, scrolling and parsing of replies, and use a fake device for the recovery record only. Replaying report fixtures against a fake transport for stale replies, lost acknowledgements, rollback and reconnect is planned. Hardware tests remain explicit and never run as part of ordinary CI.
