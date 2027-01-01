import Carbon
import CommandAPI
import SwiftUI

/// A small panel in which single keys choose something. The caller supplies the content.
@MainActor public final class SwitcherPanel {
    public struct Actions {
        let key: (String, Bool) -> Bool
        let accept: () -> Void
        let settings: () -> Void
        let closed: () -> Void

        /// `key` returns whether it used the key: a lowercase Latin letter or a digit, and whether ⌘ was held.
        public init(
            key: @escaping (String, Bool) -> Bool, accept: @escaping () -> Void, settings: @escaping () -> Void,
            closed: @escaping () -> Void
        ) {
            self.key = key
            self.accept = accept
            self.settings = settings
            self.closed = closed
        }
    }

    enum Key: Equatable { case cancel, accept, character(String, command: Bool) }

    private let host: PanelHost

    public init(_ host: PanelHost) { self.host = host }

    /// Opens the panel, or closes the open one.
    public func toggle(_ invocation: Invocation, title: String, actions: Actions, content: some View) {
        if host.isOpen(self) { return hide() }
        guard let window = KeyPanel.make(on: invocation.display, height: 420) else { return }
        let settings = { [weak self] in
            self?.hide()
            actions.settings()
        }
        window.openSettings = settings
        window.onKey = { [weak self] in Self.handle($0, actions) { self?.hide() } }
        host.open(
            self, window, content: SwitcherView(title: title, settings: settings, content: content),
            shortcut: { event in
                guard case .character(let key, let command) = Self.key(for: event) else { return false }
                return actions.key(key, command)
            }, closed: actions.closed)
    }

    public func hide() { host.close(self) }

    /// Returns whether the key was used.
    static func handle(_ event: NSEvent, _ actions: Actions, cancel: () -> Void) -> Bool {
        // The key that opened this panel may still be held down.
        if event.isARepeat { return true }
        switch key(for: event) {
        case .cancel: cancel()
        case .accept: actions.accept()
        case .character(let key, let command): return actions.key(key, command)
        case nil: return false
        }
        return true
    }

    static func key(for event: NSEvent) -> Key? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(event.keyCode) {
        case kVK_Escape where modifiers.isEmpty: return .cancel
        case kVK_Return where modifiers.isEmpty, kVK_ANSI_KeypadEnter where modifiers.isEmpty: return .accept
        default: break
        }
        guard modifiers.isEmpty || modifiers == .command,
            // The command modifier gives the Latin letter in every input mode.
            let character = event.characters(byApplyingModifiers: .command)?.lowercased(), !character.isEmpty
        else { return nil }
        return .character(character, command: modifiers == .command)
    }
}

private struct SwitcherView<Content: View>: View {
    let title: String
    let settings: () -> Void
    let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PaletteMark()
                Text(title).font(.system(size: 15, weight: .medium)).padding(.leading, 2).allowsHitTesting(false)
                Spacer()
                PaletteSettingsButton(action: settings)
            }.modifier(PaletteHeader())
            ScrollView { content.padding(.horizontal, 18).padding(.bottom, 18) }
        }
        .modifier(PalettePanel())
    }
}
