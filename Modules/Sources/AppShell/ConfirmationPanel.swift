import Carbon
import CommandAPI
import SwiftUI

@MainActor public final class ConfirmationPanel: NSObject, NSWindowDelegate {
    private var panel: KeyPanel?
    private var model: ConfirmationModel?

    /// Returns whether the user confirmed. Leaving the panel or asking again cancels.
    public func ask(_ confirmation: Confirmation, on display: UInt32) async -> Bool {
        model?.finish(false)
        guard let window = KeyPanel.make(on: display, height: 190) else { return false }
        return await withCheckedContinuation { answer in
            let model = ConfirmationModel { [weak self] confirmed in
                self?.close()
                answer.resume(returning: confirmed)
            }
            window.delegate = self
            window.onKey = { event in
                // The Return that ran the command may still be held down.
                if !event.isARepeat, let key = Self.key(for: event) { model.handle(key) }
                return true
            }
            panel = window
            self.model = model
            window.present(ConfirmationPanelView(model: model, confirmation: confirmation))
        }
    }

    public func windowDidResignKey(_ notification: Notification) { model?.finish(false) }

    private func close() {
        let old = panel
        panel = nil
        model = nil
        old?.delegate = nil
        old?.orderOut(nil)
        old?.contentView = nil
    }

    private static func key(for event: NSEvent) -> ConfirmationModel.Key? {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return nil }
        switch Int(event.keyCode) {
        case kVK_UpArrow, kVK_DownArrow: return .toggle
        case kVK_Return, kVK_ANSI_KeypadEnter: return .accept
        case kVK_Escape: return .cancel
        default: return nil
        }
    }
}

@MainActor final class ConfirmationModel: ObservableObject {
    enum Key { case toggle, accept, cancel }

    @Published private(set) var confirms = false
    private var answer: ((Bool) -> Void)?

    init(finish: @escaping (Bool) -> Void) { answer = finish }

    func handle(_ key: Key) {
        switch key {
        case .toggle: confirms.toggle()
        case .accept: finish(confirms)
        case .cancel: finish(false)
        }
    }

    /// Only the first answer counts.
    func finish(_ confirmed: Bool) {
        let answer = answer
        self.answer = nil
        answer?(confirmed)
    }
}

struct ConfirmationView: View {
    let message: String
    let action: String
    let symbol: String
    let confirms: Bool
    let accept: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(message).font(.system(size: 13.5, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading).padding(8).padding(.vertical, 6)
            Button(action: cancel) {
                PaletteRow(title: "Cancel", symbol: "arrow.uturn.backward", active: !confirms)
            }
            Button(action: accept) { PaletteRow(title: action, symbol: symbol, active: confirms) }
            Spacer(minLength: 0)
        }.buttonStyle(.plain).padding(8)
    }
}

private struct ConfirmationPanelView: View {
    @ObservedObject var model: ConfirmationModel
    let confirmation: Confirmation
    @State private var opened = Date.now

    var body: some View {
        ConfirmationView(
            message: confirmation.message, action: confirmation.action, symbol: "checkmark",
            confirms: model.confirms, accept: accept, cancel: { model.finish(false) })
            .overlay(alignment: .bottomTrailing) { operations }
            .modifier(PalettePanel())
    }

    private var operations: some View {
        HStack(spacing: 16) {
            Button { model.handle(.accept) } label: {
                HStack(spacing: 8) {
                    Text("Choose")
                    Keycap("↩")
                }
            }
            Button { model.handle(.cancel) } label: {
                HStack(spacing: 8) {
                    Text("Cancel").foregroundStyle(.secondary)
                    Keycap("esc")
                }
            }
        }.modifier(PaletteBar())
    }

    /// The second click of a double-click in the palette may land here.
    private func accept() {
        if Date.now.timeIntervalSince(opened) > NSEvent.doubleClickInterval { model.finish(true) }
    }
}
