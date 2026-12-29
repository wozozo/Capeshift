# Process Manager

Capeshift on macOS 14+ combines [Kill Process](https://www.raycast.com/rolandleth/kill-process) and [Port Manager](https://www.raycast.com/lucaschultz/port-manager) so someone can start from a busy app or a port in use and reach the same confirmation flow. Process Manager uses one searchable panel and acts on one explicitly confirmed process at a time.

## Use cases

Optimize for a developer who runs `npm run dev` and gets EADDRINUSE or a server on 3001 because 3000 is occupied. The useful answer is which project owns 3000, what else would stop, and whether to retry. Only this scenario has reported frequency. The remaining priorities are design estimates.

| Priority | Question | Entry and outcome |
|---|---|---|
| Primary | What is using 3000? | Type `:3000` in the main palette. Inspect one owner and confirm termination without navigating a list. |
| Common follow-up | Which dev servers did I leave running? | Select **Ports** in **Process Manager**, filter by project folder or runtime and select a listener. |
| Common follow-up | Why is the port still occupied? | Show the surviving or replacement owner and whether the PID changed. |
| On demand | What else does this process have open? | Inspect its listeners, connections and open files without leaving the panel. |
| Secondary | Which process is consuming CPU or memory? | Open **Process Manager** and sort or search, then use the same inspector and confirmation. |

### Shortest path from the terminal

1. Invoke the existing palette and type `:3000`. Show **Inspect TCP Port 3000** immediately. Build the candidate locally without launching a subprocess per keystroke. Return starts a fresh lookup. A held Return cannot confirm.
2. For one eligible owner, go directly to the shared confirmation view. For example, show **Terminate node on TCP 3000?**, then `~/src/shop/web`, `PID 8421 · 127.0.0.1:3000` and **Also listening on 9229** if applicable. Show the full executable and working directory in expandable details. Explain that stopping the process affects all its ports. Keep Cancel selected. ↓ then Return confirms. Esc returns to the terminal without acting.
3. For multiple owners, show only matching rows and require an explicit selection. For an inaccessible owner explain why it is read-only. For no match show “No visible TCP listener on 3000” with Reload. Never guess from a process name, a neighboring port or an outgoing connection.
4. Once the original owner exits and a fresh check finds no listener, close the direct lookup, restore the original app if focus is still ours and show “No listener found on 3000. Retry your command.” Never paste or run a shell command. If the owner released the port but remains alive, report both facts. If a new owner appears, show it unselected. A watcher may have restarted the server. Never chase its parent or replacement.

### One command with two views

Register **Process Manager** once in System, retaining `system.killProcess` for shortcuts and mouse assignments. Search aliases include `kill`, `port`, `lsof`, both former command names and their Japanese keywords. Open Processes by default. Switch to Ports in the panel or enter a port directly in the palette.

| Scope | Query | Meaning |
|---|---|---|
| Main palette | `:3000` or `port:3000` | Inspect exactly TCP 3000 |
| Main palette | `3000` | Preserve existing calculator and search behavior |
| Ports | empty or `:` | All visible TCP listeners |
| Ports | `3000` | Exact port |
| Ports | `shop` or `node` | Literal match in working directory, process name or executable |
| Processes | `3000` | PID or name |
| Either panel view | `:3000` or `port:3000` | Filter Ports without opening confirmation until Return |

Accept decimal ports 1–65535 only. An invalid prefixed query never targets a PID. In the panel show an inline error. A lone colon in Processes shows all ports. Respect IME composition. Switching views clears selection and query. Start with no row selected. Changing the sort order or query clears selection and scrolls to the top. Press ↓ to select the first row. Background refresh preserves the scroll position and the selected identity, including the port for listener rows. Clear a vanished selection. ↑/↓ moves, Return requests normal termination, ⌘R reloads and Esc backs out. Offer Force Kill as a secondary explicit action with its own confirmation, especially if normal termination times out.

**Ports** sorts by port then PID. Lead with port, process name and home-relative working directory, then PID and bind addresses. A directory is a clue, not proof of project identity. Fall back to executable path when unavailable. Group IPv4 and IPv6 bindings of the same owner and port into one row. Keep distinct owners separate. Show every listening port of a multi-port owner in confirmation. Format IPv6 with brackets.

**Processes** shows app or executable name, PID, CPU and Memory (RSS). Search by name, executable path or PID. Tab toggles descending CPU and memory. Keep ties stable. Use the same row actions and inspector.

### A compact lsof inspector

Space or a Details button on a selected row opens an inline inspector when the search field is not consuming the key. Keep a visible Details button during confirmation. Esc restores the previous view, query and selection. Never change the target when navigating back.

- Show working directory, executable, PID and listening addresses first. Select another listening port to see its owners. Return to the previous view with Back.
- Load **Connections** and **Open Files** only when expanded for this PID. Separate established TCP endpoints from listeners. Show regular files with numeric descriptors, collapse duplicate paths and omit mapped libraries, devices and pipes. Filter locally. Allow copying a displayed value and revealing an accessible file or directory in Finder.
- Keep inspection read-only. Closing a single descriptor, disconnecting a socket, or terminating from an individual file row is outside scope. Never imply that an open file is locked. Indicate incomplete or inaccessible details.

## Confirming and checking the result

Use the history panel’s inline `ConfirmationView` pattern. Freeze the target and pause refresh. Show name, PID, path and the exact action. Warn about unsaved work for force and background termination. Select Cancel by default, ignore key repeats and block duplicate submissions. Esc returns to the originating list with the query intact, or dismisses a direct single-owner lookup. Losing focus cancels an unsubmitted action.

1. Require PID > 1, a verified start time (seconds and microseconds), and matching real and effective UIDs for the current user. Exclude Capeshift itself, Finder and session-critical processes such as loginwindow, WindowServer and launchd. Check eligibility in the service even if the UI has disabled the row.
2. For a port action, refresh the selected owner’s listeners before showing confirmation and again after acceptance. Require the same port, addresses and set of affected listeners. If a binding changed, disappeared or cannot be checked, abort and refresh. Immediately before acting, re-read identity, ownership, executable and app classification. Reject changes or missing evidence and refresh. For apps retain the selected NSRunningApplication and check that it still matches. For raw signals the check and send are separate system calls, leaving a small PID reuse race.
3. Ask a regular app to [terminate](https://developer.apple.com/documentation/appkit/nsrunningapplication/terminate%28%29) or explicitly forceTerminate. For a background process use [Darwin.kill](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/kill.2.html) with SIGTERM or explicit SIGKILL. Never escalate automatically, run sudo, send to a group or retry by name.
4. Poll off the main thread for up to two seconds. Report exit only after the original identity is gone. Distinguish already exited, permission denied, unverifiable result and still running. A save dialog may need attention. Leave the list open if still focused and refresh. Never follow a replacement PID. For Ports, rescan the selected port even on timeout. Report “Still listening”, “No visible listener” or “Couldn’t verify port” independently of process exit. A scan cannot guarantee that a future bind will succeed. If focus moved after submission, report via the existing notice without reopening the panel.

## Integration and sampling

- **CapeshiftApp** registers Process Manager alongside Clipboard History and connects ProcessSnapshot to the ProcessItem protocol. `PanelHost` closes it and passes keys to it, like the other panels. Each descriptor opens a view, so confirmation belongs after target selection. No individual PID becomes a command, shortcut or synced preference.
- For direct lookups, register a hidden text-input action (`system.inspectTCPPort`) with no shortcut. In the existing palette composition closure, emit a Candidate carrying the validated port as text only for an unscoped exact match. Keep explicit web and quicklink keywords ahead of it. Honor the Process Manager disabled state at search and execution. Revalidate the value in the handler. Use a stable usage ID and never store the query, PID or path. The handler only presents the panel.
- **SystemCommands** owns a process service for snapshots, identity checks, policy, signal delivery and exit verification. Run collection away from the main actor. Use NSRunningApplication for regular app names and quit requests. Keep OS objects and signal choices inside the feature.
- **AppShell** owns ProcessPanel and its model, using KeyPanel, SearchField and ConfirmationView. ProcessItem exposes row data and asynchronous actions to the panel. Keep CommandAPI, CommandRuntime and the package dependency graph unchanged.
- Launch `/bin/ps -Aww -o pid=,uid=,pcpu=,rss=,comm=` directly with LC_ALL=en_US.UTF-8. Drain output concurrently, check exit status, bound execution and exclude the sampler PID. Split only the first four whitespace-delimited fields. Preserve spaces in the remainder. Skip malformed rows. Never collect arguments or environment variables. Use RSS × 1024 for all rows and label the metric **Memory (RSS)**. CPU can exceed 100%. Do not persist or log snapshots.
- For actionable rows use PROC_PIDTBSDINFO and proc_pidpath, using the native executable path because ps may return just a name. Use PID plus start time for selection. Rows without a verified identity are informational only. Refresh eligibility before confirmation and again before delivery.

On one development Mac running macOS 27.3.1, proc_listallpids returned 760 entries. PROC_PIDTBSDINFO succeeded for 545, all owned by the current user. proc_pid_rusage also returned physical footprint for those 545. A separate ps sample included root processes and took about 20 ms. Counts vary between samples. The current target has hardened runtime enabled and no App Sandbox entitlement. Verify the signed app on macOS 14 before release.

### Listener sampling

Refresh the visible list immediately and every two seconds, with one collection in flight. Coalesce requests, discard late results and pause during inspection or confirmation. Stop on dismissal except for verifying an already submitted request. Disable actions on stale or partial results. Direct lookup starts with a port-specific scan. Run a full listener scan only for the list, and a PID-scoped scan for owner details. Filter snapshots locally while typing. Run `/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -F0pftnT` directly without elevation. Parse process, file descriptor, socket state, address and IP family fields by their tags. Reset file state at each descriptor and process state at each PID. Parse the numeric port from the final colon, preserving IPv6 addresses. Ignore established connections and UDP.

Join by PID to the process snapshot and apply the same identity checks. Missing process details leave a read-only row. For the confirmation checks use `-a -p <pid> -iTCP -sTCP:LISTEN` with the same output flags to intersect owner and socket criteria. For the final check use `-iTCP:<port>` across all visible owners. Treat a clean empty selection separately from diagnostics, partial output or timeout. On failure disable termination and offer retry. Never infer that a port is free from a failed scan.

For working directories, batch visible owner PIDs with `lsof -nP -a -p <pid-list> -d cwd -F0pftnT`. Limit to verified current-user identities. Resolve all eligible listeners for directory search, keeping rows visible while details arrive. Cache only within the panel by PID and start time. Refresh the selected directory on confirmation and require review if the displayed directory changes. For expanded details use `lsof -nP -p <pid> -F0pftnT`. Parse NUL-delimited fields and record boundaries so filenames with spaces or newlines survive. Reject output over 8 MiB and discard results for a changed identity. Never read file contents.

Read-only testing on the development Mac found one PID with two wildcard listeners on TCP 7000, one per IP family. Filtering by PID and port returned both records. A disposable Node listener on an ephemeral loopback port reproduced EADDRINUSE on a second bind. Port lookup identified the owner and a cwd query returned its working directory. After closing the test listener the second bind succeeded. In a separate test the panel stopped a disposable Node server and verified that no listener remained.

## Validation and later work

The package tests cover port parsing, dual-stack and shared listeners, duplicate descriptors, file and connection filtering, malformed output, confirmation defaults and duplicate submissions. Local checks with disposable Node servers exercised cancellation, normal and forced exit, changed bindings during confirmation, a replacement owner, a server ignoring SIGTERM, open files and established connections.

Still to check on macOS 14 hardware are permission failures, save dialogs, focus restoration across displays and the signed app under load. PID reuse between the final identity check and a raw signal remains possible.

## Outside the first release

Drop saved port labels, address filters, dedicated copy commands, extra menu bar lists and settings for signal defaults. A live directory is more useful when several projects reuse 3000. Keep a single Copy action on displayed values. Defer reverse file-to-process lookup until there is demand. Avoid bulk termination, process-tree termination, restart, framework detection, helper grouping, widgets and AI tools. RSS can double-count shared pages. Never silently switch to another owner, automatically retry a development command or bypass confirmation.
