import Combine
import SwiftUI

/// A window that stays open behind other apps: the settings or the chats.
final class SettingsPanel: NSPanel {
    /// Set while a panel over another app closes. AppKit would otherwise give the keyboard to such a window.
    static var yieldsKey = false
    override var canBecomeMain: Bool { true }
    override var canBecomeKey: Bool { !Self.yieldsKey }
}

/// The windows of Capeshift itself: the settings and the chats.
@MainActor public final class AppWindows: NSObject, NSWindowDelegate {
    /// The ID of the first permission on the General page, to scroll to.
    public static let permissions = "permissions"

    private(set) var settings: SettingsPanel?
    private(set) var chat: SettingsPanel?
    private var navigation = SettingsNavigation(.general)
    private var settingsRelease: Task<Void, Never>?
    private var appBeforeQuestion: NSRunningApplication?

    /// `item` is the ID of a row to scroll to on the requested page.
    public func configure<Content: View, Prompt: ViewModifier>(
        issues: [String], requestedPage: SettingsPage? = nil, item: String? = nil,
        shortcuts: AnyPublisher<[SettingsMatch], Never> = Empty().eraseToAnyPublisher(), prompt: Prompt,
        @ViewBuilder content: @escaping (SettingsPage, String?) -> Content
    ) {
        if let settings, settings.isVisible || settings.isMiniaturized {
            if let requestedPage { navigation.open(requestedPage) }
            navigation.target = item
            bringForward(settings)
            return
        }
        let window =
            settings
            ?? SettingsPanel(
                contentRect: .init(x: 0, y: 0, width: 800, height: 640),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered, defer: false)
        window.hidesOnDeactivate = false
        window.title = "Capeshift Settings"
        window.titleVisibility = .hidden
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 720, height: 460)
        navigation = SettingsNavigation(requestedPage ?? .general, shortcuts: shortcuts)
        navigation.target = item
        let root = SettingsView(navigation: navigation, issues: issues, content: content)
            .modifier(prompt)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = [.minSize]
        host.sceneBridgingOptions = .toolbars
        window.contentView = host
        if settings == nil {
            window.center()
            if let area = window.screen?.visibleFrame {
                let offset = min(140, max(0, area.maxY - window.frame.maxY - 18))
                window.setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.minY + offset))
            }
        }
        window.delegate = self
        settings = window
        bringForward(window)
    }

    public func closeSettings(ifShowing page: SettingsPage) {
        guard navigation.page == page, let settings, settings.isVisible, settings.attachedSheet == nil else { return }
        settings.performClose(nil)
    }

    /// Opens the chat window, or brings it to the front. The content is built only once, so it keeps its state.
    public func showChat<Content: View>(@ViewBuilder _ content: () -> Content) {
        let window = chat ?? makeChat(content())
        chat = window
        // Unlike the settings, this is a place to work in, so other apps give way to it.
        NSApp.activate(ignoringOtherApps: true)
        bringForward(window)
    }

    private func makeChat(_ content: some View) -> SettingsPanel {
        let window = SettingsPanel(
            contentRect: .init(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.hidesOnDeactivate = false
        window.title = "AI Chat"
        // The content shows the title with the model.
        window.titleVisibility = .hidden
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 640, height: 420)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.minSize]
        host.sceneBridgingOptions = [.toolbars, .title]
        window.contentView = host
        window.center()
        window.setFrameAutosaveName("AIChat")
        window.delegate = self
        return window
    }

    private func bringForward(_ window: NSWindow) {
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        // The Dock shows Capeshift only while the settings or the chats are open.
        NSApp.setActivationPolicy(.regular)
        // Let the palette finish resigning key before ordering the window.
        DispatchQueue.main.async {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        guard closing === settings || closing === chat else { return }
        let open = [settings, chat].contains { $0 !== closing && ($0?.isVisible == true || $0?.isMiniaturized == true) }
        if !open { NSApp.setActivationPolicy(.accessory) }
    }

    /// Keeps the settings above other apps while macOS asks the user something. macOS then returns to the app that
    /// was active before, whose windows would cover the settings.
    public func keepSettingsInFront(_ on: Bool) {
        settingsRelease?.cancel()
        guard let settings else { return }
        if on {
            settings.level = .floating
            appBeforeQuestion = NSWorkspace.shared.frontmostApplication
            return
        }
        settingsRelease = Task {
            // The other app becomes active shortly after the answer.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            // This alone puts the settings behind the active app.
            settings.level = .normal
            let front = NSWorkspace.shared.frontmostApplication
            // The user may have moved on to another app.
            if settings.isVisible, front == appBeforeQuestion || front == .current { settings.orderFrontRegardless() }
        }
    }
}
