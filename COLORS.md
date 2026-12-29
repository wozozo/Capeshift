# Color Picker

For macOS 14+. Pick one screen pixel and copy one string. Show swatches in the existing Clipboard History. No separate color history, favorites, conversion panel, image extraction or AI.

## Interaction

Run **Pick Color** from the palette, a shortcut, a mouse binding or the existing menu bar. Click a pixel to copy uppercase HEX immediately. Show **Copied #FF6363** and leave focus with the original app. Esc cancels silently and preserves the clipboard.

Choose a different format before sampling by searching for **Pick Color RGB**, for example, or by using the **Color Picker** submenu. Each row can have its own shortcut. The choice applies to that invocation only. In **Settings → Color Picker**, enable or disable individual formats and assign shortcuts. Open Clipboard Settings from there to manage history recording.

Choose **Settings → Sync → Color Picker** on each Mac to sync format switches. Update all Macs first because older versions pause sync when they encounter this section. **Shortcuts** syncs key assignments separately. Sampled values and clipboard history stay out of settings sync.

| Command | Stable ID | Output for the same sRGB color |
|---|---|---|
| Pick Color (HEX) | `color.pick` | `#FF6363` |
| Pick Color (Lowercase HEX) | `color.pick.hexLower` | `#ff6363` |
| Pick Color (HEX Without #) | `color.pick.hexBare` | `FF6363` |
| Pick Color (RGB) | `color.pick.rgb` | `rgb(255, 99, 99)` |
| Pick Color (HSL) | `color.pick.hsl` | `hsl(0, 100%, 69.41%)` |
| Pick Color (Display P3) | `color.pick.p3` | `color(display-p3 0.9283 0.4287 0.4096)` |

Use `color picker`, `eyedropper`, `スポイト` and `採色` as aliases for the default command. Put it first in the submenu. Include the format in each title for direct search. No new default key bindings. Screen samples represent the visible composite, so do not infer the source layer's opacity.

## Clipboard History

In [HistoryPanel](Modules/Sources/AppShell/HistoryPanel.swift), replace the document icon for a recognized color with a small rounded swatch with a thin contrasting border. Keep the exact copied text as the row label. Show a larger swatch above the selectable text in the preview. Copy and paste still use the original string.

Use the normal ClipboardWatcher path. Respect recording, exclusions, access, retention and deletion settings. No direct insertion, duplicate record, image payload or database migration. Recognize existing entries and copies from other apps too.

Match the entire string against the six output forms above. Validate finite components and ranges. Use sRGB for HEX, RGB and converted HSL, and Display P3 for P3. Render the copied representation, including any rounding or clipping. Fall back to ordinary text for invalid input or embedded codes. Bare six-digit HEX is ambiguous, so even `123456` gets a swatch while remaining searchable and pasteable as text.

Use a bounded parser in AppShell for both rows and previews. [HistoryStore](Modules/Sources/History/HistoryStore.swift) flattens newlines and limits titles to 200 characters. Reject titles at the limit and require the exact single-line output syntax. For previews validate the original content before display formatting. Test all six forms, malformed values, long text, disabled recording and unchanged paste output.

## Implementation

- Follow the [Raycast Swift picker](https://github.com/raycast/extensions/blob/f84dbbf4808bfbd5c1f2bb814326d2317e539a41/extensions/color-picker/swift/color-picker/Sources/ColorPicker.swift) and use [NSColorSampler](https://developer.apple.com/documentation/appkit/nscolorsampler). Add a small sampler and format enum in the existing SystemCommands target. No new target, dependency, capture overlay or persistent state.
- In [ClipboardFeature](App/ClipboardFeature.swift), map the enum to grouped Actions with input and output `.none`. Share one sampler and one handler. Use the existing grouped menu section and shortcut catalog. Avoid registering the same commands as workflows because the menu lists workflows separately.
- Start on the main actor after the palette hides or menu tracking ends. Guard against overlapping requests because the system can attach multiple callers to the same session. Release the guard with `defer`. Map nil to `CancellationError`, check task cancellation after sampling and report conversion failures separately.
- For P3, convert directly to `.displayP3` and round to four decimals. For other formats use `.extendedSRGB` and clamp each encoded channel to 0…1. Round to nearest byte for RGB and fixed-width HEX. Compute HSL before byte rounding, use zero hue for neutrals, wrap rounded 360° to zero and keep up to two decimals. Use a decimal point in all locales and strip trailing fractional zeros.
- Snapshot `clipboardRevision` immediately before sampling. Pass it as `clipboardChangeCount` in a local Invocation to [writeText](Modules/Sources/Clipboard/Clipboard.swift) so a newer copy wins. Show the formatted value via `desktop.notice` only after a successful write. Leave descriptor completion empty to avoid a second notification.
- Start with `needsScreen: false` for the system sampler. Verify behavior with Screen Recording and Accessibility denied before shipping.

## Verification

The async sampler type-checked locally. AppKit converted the example sRGB color to the P3 components above. P3 red gave extended sRGB approximately (1.0931, −0.2268, −0.1501), so test that P3 stays intact while HEX clips to `#FF0000`.

[The tests](Modules/Tests/CapeshiftTests/SystemTests.swift) cover the six formats, conversion back to a swatch, out-of-gamut red, black, white and invalid inputs. Manual checks remain for cancellation, repeat triggers, an intervening copy, mixed-profile displays, focus and one notification per successful pick.
