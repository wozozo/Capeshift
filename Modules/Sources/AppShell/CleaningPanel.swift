import Carbon
import SwiftUI

@MainActor public final class CleaningPanel: NSObject, NSWindowDelegate, ObservableObject {
    private var picker: KeyPanel?
    private var panel: NSPanel?
    private var answer: CheckedContinuation<Int?, Never>?
    @Published fileprivate var selection = 0
    @Published fileprivate var deadline: TimeInterval?
    public var resume: () -> Void = {}

    public func choose(_ options: [String], selected: Int, on display: UInt32) async -> Int? {
        guard picker == nil, let window = KeyPanel.make(on: display, height: 300) else { return nil }
        return await withCheckedContinuation { answer in
            self.answer = answer
            selection = selected
            picker = window
            window.delegate = self
            window.onKey = { [weak self] event in
                guard let self else { return false }
                switch Int(event.keyCode) {
                case kVK_UpArrow: selection = max(0, selection - 1)
                case kVK_DownArrow: selection = min(options.count - 1, selection + 1)
                case kVK_Escape: finish(nil)
                case kVK_Return, kVK_ANSI_KeypadEnter:
                    if !event.isARepeat { finish(selection) }
                default: break
                }
                return true
            }
            window.present(DurationPicker(model: self, options: options))
        }
    }

    public func windowDidResignKey(_ notification: Notification) { finish(nil) }

    fileprivate func finish(_ index: Int?) {
        picker?.delegate = nil
        picker?.orderOut(nil)
        picker?.contentView = nil
        picker = nil
        answer?.resume(returning: index)
        answer = nil
    }

    public func show(on display: UInt32) {
        if let panel { panel.orderFrontRegardless(); return }
        guard let area = (NSScreen.screens.first { $0.displayID == display } ?? NSScreen.main)?.visibleFrame else {
            resume()
            return
        }
        let content = CleaningView(rootView: Countdown(model: self))
        let size = content.fittingSize
        let window = NSPanel(
            contentRect: CGRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 60,
                width: size.width, height: size.height),
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        window.level = .statusBar
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = content
        window.orderFrontRegardless()
        panel = window
    }

    public func started(_ deadline: TimeInterval) {
        self.deadline = deadline
        announce("Keyboard paused. Click Resume Keyboard or press Control U to resume.")
    }

    public var active: Bool { deadline != nil }

    public func hide() {
        if deadline != nil { announce("Keyboard resumed") }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        deadline = nil
    }

    private func announce(_ message: String) {
        guard let panel else { return }
        NSAccessibility.post(element: panel, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

private struct DurationPicker: View {
    @ObservedObject var model: CleaningPanel
    let options: [String]
    @State private var opened = Date.now

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Clean Keyboard").font(.headline)
                Spacer()
                Button("Cancel") { model.finish(nil) }
            }.padding(10)
            ForEach(options.indices, id: \.self) { index in
                Button {
                    if Date.now.timeIntervalSince(opened) > NSEvent.doubleClickInterval { model.finish(index) }
                } label: {
                    PaletteRow(title: options[index], symbol: "timer", active: model.selection == index)
                }.buttonStyle(.plain)
            }
            Text("Mouse stays active. Fn, media keys and Touch ID may still work.")
                .foregroundStyle(.secondary).padding(10)
        }.padding(8).modifier(PalettePanel())
    }
}

private final class CleaningView: NSHostingView<Countdown> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct Countdown: View {
    @ObservedObject var model: CleaningPanel

    var body: some View {
        VStack(spacing: 12) {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                if let deadline = model.deadline {
                    let left = max(0, Int(ceil(deadline - ProcessInfo.processInfo.systemUptime)))
                    Text("Keyboard paused · \(String(format: "%d:%02d", left / 60, left % 60))")
                } else { Text("Release all keys to start") }
            }.font(.headline).monospacedDigit()
            HStack(spacing: 14) {
                Button("Resume Keyboard", action: model.resume).buttonStyle(.borderedProminent)
                Text("⌃U").foregroundStyle(.secondary)
            }
        }.padding(20).frame(width: 290).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}
