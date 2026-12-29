import AppKit
import AppShell
import Clipboard
import CommandAPI
import Input
import Snippets

/// Whether ⌘V would reach the app that was in front when the command started.
@MainActor func canPaste(into context: Invocation) -> Bool {
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    // Settings can hold the keyboard focus while another app stays in front.
    return front != nil && front == context.frontPID && front != ProcessInfo.processInfo.processIdentifier
        && NSApp.keyWindow == nil
}

/// What to tell the user when the text stays on the clipboard because ⌘V wasn't sent.
func unsentPaste(_ error: Error? = nil) -> (message: String, error: Bool) {
    if case Failure.accessibility? = error as? Failure {
        return ("Copied. Allow Accessibility in Settings to paste automatically.", true)
    }
    return ("Copied. Press ⌘V to paste.", false)
}

/// Pastes text and expands snippets through a clipboard loan, then gives the clipboard back.
@MainActor final class SnippetPaster {
    private enum Wait {
        /// How long the target app has to read the text.
        static let read = Duration.seconds(1)
        /// Lets the target app finish pasting before the cursor moves and the clipboard changes.
        static let settle = Duration.milliseconds(200)
    }

    private let watcher: ClipboardWatcher
    private let notice: (String, _ error: Bool) -> Void
    /// Set while a paste or expansion is in progress. Another one meanwhile is ignored.
    private(set) var busy = false
    var cleaning: () -> Bool = { false }

    init(watcher: ClipboardWatcher, notice: @escaping (String, _ error: Bool) -> Void) {
        self.watcher = watcher
        self.notice = notice
    }

    func paste(_ snippet: Snippet, _ context: Invocation) async {
        await paste(context) { try await self.resolve(snippet) }
    }

    /// Pastes the text as it is, even if it looks like it has placeholders.
    func paste(text: String, _ context: Invocation) async {
        await paste(context) {
            await self.watcher.poll()
            return (text, 0)
        }
    }

    private func paste(
        _ context: Invocation, resolve: () async throws -> (text: String, trailing: Int)
    ) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let (text, trailing) = try await resolve()
            guard !cleaning(), canPaste(into: context) else {
                try await write(text)
                let reason = unsentPaste()
                return notice(reason.message, reason.error)
            }
            // Nothing may run between the backup and the loan, so a newer copy is never replaced.
            let backup = clipboardAccessBlocked ? nil : try? ClipboardBackup()
            let loan = try ClipboardLoan(text, replacing: backup)
            // The user may have switched apps during the waits above.
            guard canPaste(into: context) else { return keep(loan, telling: unsentPaste()) }
            do { try sendPaste() } catch { return keep(loan, telling: unsentPaste(error)) }
            guard await loan.waitForRead(limit: Wait.read) else { return keep(loan, telling: unsentPaste()) }
            try? await Task.sleep(for: Wait.settle)
            if canPaste(into: context) { sendCursorLeft(trailing) }
            giveBack(loan, backedUp: backup != nil)
        } catch {
            notice(error.localizedDescription, true)
        }
    }

    /// Replaces the typed keyword with the snippet. Ends the expander's hold exactly once on every path.
    func expand(_ keyword: String, _ snippet: Snippet?, with expander: Expander) async {
        guard !busy, !cleaning(), let snippet, expander.ready else { return expander.end(.replay) }
        busy = true
        defer { busy = false }
        let start = ContinuousClock.now
        let text: String, trailing: Int
        do { (text, trailing) = try await resolve(snippet) } catch {
            expander.end(.replay)
            return notice(error.localizedDescription, true)
        }
        // Nothing may run between the backup and the loan, so a newer copy is never replaced.
        let backup: ClipboardBackup?
        do { backup = clipboardAccessBlocked ? nil : try ClipboardBackup() } catch {
            expander.end(.replay)
            return notice(Self.unpreserved, true)
        }
        let loan: ClipboardLoan
        do { loan = try ClipboardLoan(text, replacing: backup) } catch {
            expander.end(.replay)
            return notice(error.localizedDescription, true)
        }
        guard await expander.commit(keyword) else {
            restore(loan)
            expander.end(.replay)
            // The typing was released before the deletion, so the waits above took too long.
            if start.duration(to: .now) >= .seconds(HoldLimit.match) { notice(Self.unpreserved, true) }
            return
        }
        guard await loan.waitForRead(limit: Wait.read) else {
            expander.end(.retype(keyword))
            restore(loan)
            return notice("The snippet couldn’t be pasted.", true)
        }
        try? await Task.sleep(for: Wait.settle)
        expander.end(.moveLeft(trailing))
        giveBack(loan, backedUp: backup != nil)
    }

    private static let unpreserved = "Couldn’t preserve your clipboard, so the snippet wasn’t expanded."

    func copy(_ snippet: Snippet) async {
        do {
            try await write(resolve(snippet).text)
            notice("Copied", false)
        } catch {
            notice(error.localizedDescription, true)
        }
    }

    /// Copies the text as an ordinary copy, which the history records.
    private func write(_ text: String) async throws {
        _ = try await writeText.run(.text(text), Desktop.context())
    }

    /// Fills in the placeholders after receiving any copy made since the last check.
    /// Fails on an empty result, so no path replaces the clipboard with nothing.
    private func resolve(_ snippet: Snippet) async throws -> (text: String, trailing: Int) {
        let template = SnippetTemplate(snippet.text)
        if template.usesClipboard && clipboardAccessBlocked {
            throw Failure.message("Allow clipboard access to use this snippet.")
        }
        await watcher.poll()
        let result = template.resolve(clipboard: template.usesClipboard ? clipboardText() : "")
        guard !result.text.isEmpty else { throw Failure.message("This snippet has no text to insert.") }
        return result
    }

    /// Gives the clipboard back after the text was read.
    private func giveBack(_ loan: ClipboardLoan, backedUp: Bool) {
        // Without a backup, restoring would empty the clipboard.
        backedUp ? restore(loan) : keep(loan, telling: nil)
    }

    /// Puts the backup back unless a newer copy took the clipboard.
    private func restore(_ loan: ClipboardLoan) {
        if loan.restore() { watcher.ignoreCurrent() }
    }

    /// Leaves the text as an ordinary copy and, given a reason, says why it wasn't pasted.
    /// Gives the clipboard back if that fails.
    private func keep(_ loan: ClipboardLoan, telling reason: (message: String, error: Bool)?) {
        do {
            let kept = try loan.keep()
            guard let reason else { return }
            // A newer copy took the clipboard, so the text isn't there to paste.
            kept ? notice(reason.message, reason.error) : notice("The text couldn’t be pasted.", true)
        } catch {
            restore(loan)
            if reason != nil { notice("The text couldn’t be pasted.", true) }
        }
    }
}
