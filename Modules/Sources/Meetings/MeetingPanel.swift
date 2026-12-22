import SwiftUI

/// Announces meetings that started. It never takes the keyboard, so typing can’t join a call by accident.
@MainActor final class MeetingPanel {
    var join: (Meeting) -> Void = { _ in }
    var dismiss: (Meeting) -> Void = { _ in }

    private var panel: NSPanel?
    private var meetings = [Meeting]()

    /// Closes the panel when there is nothing to announce.
    func show(_ meetings: [Meeting]) {
        guard meetings != self.meetings else { return }
        self.meetings = meetings
        guard !meetings.isEmpty else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        // A click meant for whatever was here a moment ago must not join a meeting.
        let opened = Date.now
        let content = ClickableView(
            rootView: MeetingList(
                meetings: meetings,
                join: { [weak self] in
                    if Date.now.timeIntervalSince(opened) > NSEvent.doubleClickInterval { self?.join($0) }
                },
                dismiss: { [weak self] in
                    if Date.now.timeIntervalSince(opened) > NSEvent.doubleClickInterval { self?.dismiss($0) }
                }))
        let size = content.fittingSize
        let top: CGPoint
        if let panel {
            top = CGPoint(x: panel.frame.midX, y: panel.frame.maxY)
        } else {
            guard let area = NSScreen.main?.visibleFrame else {
                // Try again on the next update.
                self.meetings = []
                return
            }
            top = CGPoint(x: area.midX, y: area.maxY - area.height * 0.15)
        }
        let window = panel ?? makePanel()
        window.contentView = content
        window.setFrame(
            CGRect(x: floor(top.x - size.width / 2), y: floor(top.y - size.height), width: size.width, height: size.height),
            display: true)
        if panel == nil {
            window.alphaValue = 0
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.25
                window.animator().alphaValue = 1
            }
        }
        window.orderFrontRegardless()
        panel = window
    }

    private func makePanel() -> NSPanel {
        let window = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .statusBar
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return window
    }
}

private final class ClickableView: NSHostingView<MeetingList> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Looks like a macOS alert, with one question per meeting.
private struct MeetingList: View {
    let meetings: [Meeting]
    let join: (Meeting) -> Void
    let dismiss: (Meeting) -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                .accessibilityHidden(true)
            ForEach(meetings) { meeting in
                if meeting != meetings.first { Divider() }
                VStack(spacing: 16) {
                    VStack(spacing: 6) {
                        Text(meeting.name).font(.system(size: 13, weight: .bold)).lineLimit(3)
                        Text("\(meeting.time)\nDo you want to join the \(meeting.link?.service.rawValue ?? "") event?")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 8) {
                        AlertButton(title: "Join \(meeting.link?.service.rawValue ?? "")", prominent: true) { join(meeting) }
                        AlertButton(title: "Dismiss", prominent: false) { dismiss(meeting) }
                    }
                }.accessibilityElement(children: .contain)
            }
        }
        .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 24).frame(width: 268)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.15)))
    }
}

/// Standard buttons look disabled here, because the panel never becomes key.
private struct AlertButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: prominent ? .semibold : .regular))
                .foregroundStyle(prominent ? .primary : .secondary)
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(.primary.opacity(hovered ? 0.16 : 0.09), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }.buttonStyle(.plain).onHover { hovered = $0 }
    }
}
