import SwiftUI

/// Announces meetings that started. It never takes the keyboard, so typing can’t join a call by accident.
@MainActor final class MeetingPanel {
    var applyShadow: (NSPanel, CGFloat) -> Void = { _, _ in }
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
        if panel == nil { window.alphaValue = 0 }
        window.orderFrontRegardless()
        applyShadow(window, 16)
        if panel == nil {
            let children = window.childWindows ?? []
            for child in children { child.alphaValue = 0 }
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.25
                window.animator().alphaValue = 1
                for child in children { child.animator().alphaValue = 1 }
            }
        }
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

private struct MeetingList: View {
    let meetings: [Meeting]
    let join: (Meeting) -> Void
    let dismiss: (Meeting) -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        VStack(spacing: 0) {
            ForEach(meetings) { meeting in
                if meeting != meetings.first { Divider() }
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(meeting.name).font(.system(size: 15, weight: .semibold)).lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                            Label(meeting.time, systemImage: "clock")
                                .font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                        }
                        Spacer(minLength: 0)
                    }.padding(16)
                    Divider()
                    HStack(spacing: 8) {
                        Spacer()
                        MeetingButton(title: "Dismiss", prominent: false) { dismiss(meeting) }
                        MeetingButton(title: "Join \(meeting.link?.service.rawValue ?? "")", prominent: true) {
                            join(meeting)
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 10).background(.black.opacity(0.12))
                }.accessibilityElement(children: .contain)
            }
        }
        .frame(width: 384)
        .background(Color(white: 0.07).opacity(opaque ? 1 : 0.22))
        .background { if !opaque { MeetingBackdrop() } }
        .clipShape(.rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.2), lineWidth: 0.75))
        .environment(\.colorScheme, .dark)
    }
}

/// Keep the blur active even though the panel never becomes key.
private struct MeetingBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.appearance = NSAppearance(named: .darkAqua)
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct MeetingButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if prominent { Image(systemName: "video.fill").accessibilityHidden(true) }
                Text(title)
            }
            .font(.system(size: 12, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Color.black : .white.opacity(0.85))
            .padding(.horizontal, 12).frame(height: 30)
            .background(prominent ? Color.mint : .white.opacity(0.08), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(hovered ? 0.14 : 0)))
            .contentShape(.rect)
        }.buttonStyle(.plain).onHover { hovered = $0 }
    }
}
