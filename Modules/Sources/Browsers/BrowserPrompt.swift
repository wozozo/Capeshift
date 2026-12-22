import Carbon
import SwiftUI

enum PromptResult: Equatable { case open(Destination), copy, cancel }

struct PromptSelection {
    let destinations: [Destination]
    private(set) var index = 0

    init(destinations: [Destination]) { self.destinations = destinations }

    /// Returns the outcome once the user has decided. While Fn is held, macOS sends Home, End and Enter
    /// instead of the arrow keys and Return.
    mutating func press(keyCode: UInt16, characters: String?, command: Bool) -> PromptResult? {
        if command { return characters?.lowercased() == "c" ? .copy : nil }
        switch Int(keyCode) {
        case kVK_Escape: return .cancel
        case kVK_Return, kVK_ANSI_KeypadEnter: return .open(destinations[index])
        case kVK_LeftArrow, kVK_Home: index = max(index - 1, 0)
        case kVK_RightArrow, kVK_End: index = min(index + 1, destinations.count - 1)
        default:
            guard let number = characters.flatMap(Int.init), (1...min(9, destinations.count)).contains(number) else {
                return nil
            }
            return .open(destinations[number - 1])
        }
        return nil
    }

    /// How many icons fit side by side.
    static func columns(_ count: Int, in width: CGFloat) -> Int {
        let step = PromptView.cell + PromptView.spacing
        return max(1, min(count, Int((width - PromptView.margin * 2 + PromptView.spacing) / step)))
    }

    /// Centers the prompt on the pointer and keeps it inside the screen.
    static func frame(size: CGSize, pointer: CGPoint, in area: CGRect) -> CGRect {
        CGRect(
            x: max(area.minX, min(floor(pointer.x - size.width / 2), area.maxX - size.width)),
            y: max(area.minY, min(floor(pointer.y - size.height / 2), area.maxY - size.height)),
            width: size.width, height: size.height)
    }
}

/// Asks where to open a link, next to the pointer.
@MainActor final class BrowserPrompt {
    private(set) var panel: NSPanel?
    private var monitors = [Any]()
    private var answer: CheckedContinuation<PromptResult, Never>?

    func ask(_ options: [BrowserOption]) async -> PromptResult {
        await withCheckedContinuation {
            answer = $0
            show(options)
        }
    }

    private func show(_ options: [BrowserOption]) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return finish(.cancel) }
        // The second click of a double-click on the link must not answer the prompt.
        let opened = Date.now
        let settled = { Date.now.timeIntervalSince(opened) > NSEvent.doubleClickInterval }
        let state = PromptState(options)
        let content = ClickableView(
            rootView: PromptView(state: state, columns: PromptSelection.columns(options.count, in: area.width)) { [weak self] in
                if settled() { self?.finish(.open($0)) }
            })
        let window = PromptPanel(
            contentRect: PromptSelection.frame(size: content.fittingSize, pointer: pointer, in: area),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .statusBar
        window.hidesOnDeactivate = false
        window.allowsToolTipsWhenApplicationIsInactive = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = content
        window.press = { [weak self] event in
            let result = state.selection.press(
                keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                command: event.modifierFlags.contains(.command))
            // A key still held from before the prompt must not answer it.
            if let result, !event.isARepeat { self?.finish(result) }
        }
        window.lostKey = { [weak self, weak window] in
            // macOS can still be activating an app when the prompt appears.
            if settled() { self?.finish(.cancel) } else { DispatchQueue.main.async { window?.makeKey() } }
        }
        panel = window
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
                if settled() { self?.finish(.cancel) }
            },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                if settled(), event.window !== self?.panel { self?.finish(.cancel) }
                return event
            },
        ].compactMap { $0 }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func finish(_ result: PromptResult) {
        guard let answer else { return }
        self.answer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        let old = panel
        panel = nil
        old?.orderOut(nil)
        answer.resume(returning: result)
    }
}

private final class PromptPanel: NSPanel {
    var press: (NSEvent) -> Void = { _ in }
    var lostKey: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        lostKey()
    }
    override func keyDown(with event: NSEvent) { press(event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return false }
        press(event)
        return true
    }
}

private final class ClickableView: NSHostingView<PromptView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor private final class PromptState: ObservableObject {
    let options: [BrowserOption]
    @Published var selection: PromptSelection

    init(_ options: [BrowserOption]) {
        self.options = options
        selection = PromptSelection(destinations: options.map(\.destination))
    }
}

private struct PromptView: View {
    static let icon: CGFloat = 64
    static let cell = icon + 16
    static let spacing: CGFloat = 4
    static let margin: CGFloat = 10

    @ObservedObject var state: PromptState
    let columns: Int
    let choose: (Destination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(Array(stride(from: 0, to: state.options.count, by: columns)), id: \.self) { start in
                HStack(spacing: Self.spacing) {
                    ForEach(start..<min(start + columns, state.options.count), id: \.self, content: button)
                }
            }
        }
        .padding(Self.margin)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.15)))
        .fixedSize()
    }

    private func button(_ index: Int) -> some View {
        let option = state.options[index]
        let selected = index == state.selection.index
        return Button {
            choose(option.destination)
        } label: {
            BrowserIcon(option: option, size: Self.icon).frame(width: Self.cell, height: Self.cell)
                .background(.primary.opacity(selected ? 0.14 : 0), in: .rect(cornerRadius: 10))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).focusable(false).help(option.name).accessibilityLabel(option.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct BrowserIcon: View {
    let option: BrowserOption
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: option.app.path)).resizable().frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if let picture = option.picture.flatMap(NSImage.init(data:)) {
                    Image(nsImage: picture).resizable().scaledToFill()
                        .frame(width: size * 0.46, height: size * 0.46).clipShape(.circle)
                        .overlay(Circle().strokeBorder(.white, lineWidth: size * 0.03))
                } else if let badge = option.badge {
                    Text(badge).font(.system(size: size * 0.24, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: size * 0.38, height: size * 0.38)
                        .background(Color(white: 0.2), in: .circle)
                        .overlay(Circle().strokeBorder(.white.opacity(0.8)))
                }
            }
    }
}
