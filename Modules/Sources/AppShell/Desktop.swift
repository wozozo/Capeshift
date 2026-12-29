import Combine
import CommandAPI
import SwiftUI

/// A window that stays open behind other apps: the settings or the chats.
final class SettingsPanel: NSPanel {
    /// Set while a panel over another app closes. AppKit would otherwise give the keyboard to such a window.
    static var yieldsKey = false
    override var canBecomeMain: Bool { true }
    override var canBecomeKey: Bool { !Self.yieldsKey }
}

private final class RecognitionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var cancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { cancel?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
    }
}

@MainActor public final class Desktop: NSObject, NSWindowDelegate, NSMenuDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private(set) var settings: SettingsPanel?
    private(set) var chat: SettingsPanel?
    private var navigation = SettingsNavigation(.general)
    private var settingsRelease: Task<Void, Never>?
    private var appBeforeQuestion: NSRunningApplication?
    private var recognition: RecognitionPanel?
    private var toast: NSPanel?
    private var timeout: Task<Void, Never>?
    public var resumeKeyboard: (() -> Void)? { didSet { resumeItem.isHidden = resumeKeyboard == nil } }
    private let resumeItem = NSMenuItem(title: "Resume Keyboard", action: #selector(resumeKeys), keyEquivalent: "")
    @objc private func resumeKeys() { resumeKeyboard?() }

    public var mouseEnabled: () -> Bool = { false }
    public var pauseMouse: () -> Void = {}
    private let pauseItem = NSMenuItem(title: "Restore and Stop Mouse Control", action: #selector(stopMouse), keyEquivalent: "")
    @objc private func stopMouse() { pauseMouse() }

    public var open: (String) -> Void = { _ in }
    /// The ID of the first permission on the General page, to scroll to.
    public static let permissions = "permissions"

    /// The shortcut to show beside a command in the menu.
    public var menuKey: (String) -> (key: String, modifiers: NSEvent.ModifierFlags)? = { _ in nil }

    public var menuHidden: (String) -> Bool = { _ in false }
    public var audioProfiles: () -> [Candidate] = { [] }

    public func microphoneIndicator(_ symbol: String?, description: String) {
        status.button?.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: description) }
            ?? .capeshiftMark
        status.button?.toolTip = symbol == nil ? nil : description
        status.button?.setAccessibilityLabel(symbol == nil ? "Capeshift" : description)
    }

    /// Builds the menu with a divider between sections. Commands with a group go into a submenu.
    public func install(_ sections: [[Descriptor]]) {
        status.button?.image = .capeshiftMark
        let menu = NSMenu()
        menu.delegate = self
        resumeItem.image = CommandIcon.menuImage("keyboard")
        resumeItem.target = self
        resumeItem.isHidden = true
        var groups = [String: NSMenu]()
        for section in sections {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            for item in section {
                guard let group = item.group else {
                    add(item, to: menu)
                    continue
                }
                let submenu = groups[group] ?? NSMenu(title: group)
                if groups.updateValue(submenu, forKey: group) == nil {
                    submenu.delegate = self
                    let entry = menu.addItem(withTitle: group, action: nil, keyEquivalent: "")
                    let symbol = switch group {
                    case "Audio": "waveform"
                    case "System": "gearshape.2"
                    case "Color Picker": "eyedropper"
                    default: "macwindow"
                    }
                    entry.image = CommandIcon.menuImage(symbol)
                    entry.submenu = submenu
                }
                if item.startsSection { submenu.addItem(.separator()) }
                add(item, to: submenu)
            }
        }
        menu.insertItem(resumeItem, at: 0)
        pauseItem.image = CommandIcon.menuImage("computermouse.fill")
        pauseItem.target = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        let quit = menu.addItem(
            withTitle: "Quit Capeshift", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = CommandIcon.menuImage("power")
        status.menu = menu
    }

    private func add(_ item: Descriptor, to menu: NSMenu, id: String? = nil) {
        let entry = menu.addItem(withTitle: item.title, action: #selector(choose(_:)), keyEquivalent: "")
        if !item.symbol.isEmpty {
            entry.image = CommandIcon.menuImage(item.symbol)
        }
        entry.target = self
        entry.representedObject = id ?? item.id
    }

    /// Shortcuts can change in the settings after the menu is built.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        pauseItem.isHidden = !mouseEnabled()
        if menu.title == "Audio" {
            for item in menu.items where item.tag == 1 { menu.removeItem(item) }
            let profiles = audioProfiles()
            if !profiles.isEmpty {
                let divider = NSMenuItem.separator()
                divider.tag = 1
                menu.addItem(divider)
                for profile in profiles {
                    add(profile.info, to: menu, id: profile.id)
                    menu.items.last?.tag = 1
                }
            }
        }
        for entry in menu.items {
            if let submenu = entry.submenu, submenu.title == "Color Picker" {
                for item in submenu.items {
                    if let id = item.representedObject as? String { item.isHidden = menuHidden(id) }
                }
                entry.isHidden = submenu.items.allSatisfy(\.isHidden)
            }
            guard let id = entry.representedObject as? String else { continue }
            let shortcut = menuKey(id)
            entry.keyEquivalent = shortcut?.key ?? ""
            entry.keyEquivalentModifierMask = shortcut?.modifiers ?? []
        }
    }

    @objc private func choose(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { open(id) }
    }

    public static func context() -> Invocation {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let id = screen?.deviceDescription[.init("NSScreenNumber")] as? UInt32 ?? CGMainDisplayID()
        return Invocation(display: id, frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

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

    public func beginRecognition(cancel: @escaping () -> Void) throws {
        guard recognition == nil else { throw Failure.message("Text recognition is already in progress.") }
        let content = NSHostingView(
            rootView: HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Recognizing text…").font(.system(size: 13, weight: .medium))
                Button("Cancel", action: cancel).controlSize(.small).keyboardShortcut(.cancelAction)
            }.padding(12).background(.regularMaterial, in: .rect(cornerRadius: 13)).fixedSize())
        guard let area = NSScreen.main?.visibleFrame else { throw Failure.invalid }
        let size = content.fittingSize
        let panel = RecognitionPanel(
            contentRect: CGRect(
                x: area.midX - size.width / 2, y: area.minY + 60,
                width: size.width, height: size.height),
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.cancel = cancel
        panel.contentView = content
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        recognition = panel
        panel.makeKeyAndOrderFront(nil)
    }

    public func endRecognition() {
        recognition?.orderOut(nil)
        recognition = nil
    }

    public func layerHint(_ visible: Bool) {
        if visible {
            notice("F18    ·    S   Capture Area      T   Copy Text", persistent: true)
        } else if showingLayer {
            toast?.orderOut(nil)
            toast = nil
            showingLayer = false
            showPendingAudio()
        }
    }

    private var showingLayer = false
    private var showingError = false
    private var pendingAudio = [String]()

    private func showPendingAudio() {
        guard !pendingAudio.isEmpty else { return }
        let message = pendingAudio.joined(separator: "\n")
        pendingAudio.removeAll()
        notice(message)
    }

    public func audioNotice(_ message: String) {
        if showingError || showingLayer {
            if pendingAudio.last != message { pendingAudio.append(message) }
        } else { notice(message) }
    }

    public func notice(_ message: String, error: Bool = false, persistent: Bool = false) {
        showingLayer = persistent
        showingError = error
        timeout?.cancel()
        toast?.orderOut(nil)
        let content = NSHostingView(
            rootView: Notice(
                message, symbol: persistent ? "keyboard" : error ? "exclamationmark.circle" : "checkmark.circle"))
        guard let area = NSScreen.main?.visibleFrame else { return }
        let size = content.fittingSize
        let window = NSPanel(
            contentRect: CGRect(
                x: area.midX - size.width / 2, y: area.minY + 60,
                width: size.width, height: size.height), styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .popUpMenu
        window.hidesOnDeactivate = false
        window.contentView = content
        window.orderFrontRegardless()
        toast = window
        guard !persistent else { return }
        timeout = Task {
            try? await Task.sleep(for: .seconds(error ? 4 : 1.5))
            if !Task.isCancelled {
                window.orderOut(nil)
                toast = nil
                showingError = false
                showPendingAudio()
            }
        }
    }
}

struct Notice: View {
    private let message: String
    private let symbol: String

    init(_ message: String, symbol: String) {
        self.message = message
        self.symbol = symbol
    }

    var body: some View {
        Wrapping(width: 520) { Label(message, systemImage: symbol).font(.system(size: 13, weight: .medium)) }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(.regularMaterial, in: .rect(cornerRadius: 13)).fixedSize()
    }
}

/// Takes the natural size of its content, but wraps text at the width.
private struct Wrapping: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(.unspecified)
        return size.width <= width ? size : content.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct PrivacySection: View {
    @State private var capture = CGPreflightScreenCaptureAccess()
    @State private var accessibility = AXIsProcessTrusted()

    var body: some View {
        Section("Permissions") {
            row(
                "Screen Recording", allowed: capture,
                detail: "Capeshift captures your screen only on request. Text recognition runs locally on this Mac."
            ) {
                openSettings("Privacy_ScreenCapture")
            }
            .id(Desktop.permissions)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
            if !capture {
                Text(
                    "Allow Screen Recording to capture an area or copy text from the screen. If macOS asks, quit and reopen Capeshift."
                )
            }
            row(
                "Accessibility", allowed: accessibility,
                detail:
                    "Allow Accessibility to arrange windows, paste from clipboard history, paste and expand snippets, translate the selected text, lock the screen, control media, remap keys, and use the F18 layer."
            ) {
                // The prompt also adds Capeshift to the list in System Settings.
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                openSettings("Privacy_Accessibility")
            }
            // macOS reports this permission only while the other app is running.
            LabeledContent {
                Button("Open System Settings") { openSettings("Privacy_Automation") }
                    .accessibilityHint("Automation")
            } label: {
                Text("Automation")
                Text(
                    "Allow Automation of System Events and Finder to switch the appearance, restart, shut down, log out, and empty the Trash. macOS asks the first time."
                )
            }
        }
    }

    private func row(
        _ title: String, allowed: Bool, detail: String, request: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if allowed {
                Label("Allowed", systemImage: "checkmark")
            } else {
                Button("Open System Settings", action: request).accessibilityHint(title)
            }
            Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("Check \(title) Permission Again")
        } label: {
            Text(title)
            Text(detail)
        }
    }

    private func refresh() {
        capture = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
}
