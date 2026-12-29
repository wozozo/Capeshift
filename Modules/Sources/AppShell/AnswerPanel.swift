import Carbon
import CommandAPI
import SwiftUI

/// Shows text that takes a while to arrive, such as a translation.
@MainActor public final class AnswerPanel {
    /// Returns the answer. Meanwhile it may show the start of it.
    public typealias Load = (_ partial: @escaping @MainActor (String) -> Void) async throws -> PanelAnswer

    private let host: PanelHost
    private let actions: AnswerActions

    public init(_ host: PanelHost, _ actions: AnswerActions) {
        self.host = host
        self.actions = actions
    }

    /// `loading` is shown until the first part of the answer arrives. Closing the panel cancels it. `replaces` offers to put the answer in
    /// place of the selected text, and `automatic` does so without asking once it is complete. `markdown` applies the Markdown in the answer, in a higher panel.
    public func show(
        _ invocation: Invocation, title: String, loading: String, replaces: Bool, automatic: Bool = false,
        markdown: Bool, load: @escaping Load
    ) {
        guard let window = KeyPanel.make(on: invocation.display, height: markdown ? KeyPanel.height : 300) else { return }
        let model = AnswerModel(
            actions, invocation: invocation, replaces: replaces, automatic: automatic, markdown: markdown, load: load
        ) { [weak self] in
            guard let self else { return }
            host.close(self)
        }
        window.openSettings = { model.finish { $0.settings() } }
        window.onKey = { event in
            guard let key = Self.key(for: event) else { return false }
            // The key that opened this panel may still be held down.
            if !event.isARepeat { model.handle(key) }
            return true
        }
        host.open(
            self, window, content: AnswerView(model: model, title: title, loading: loading),
            shortcut: { event in
                guard let key = Self.key(for: event) else { return false }
                model.handle(key)
                return true
            }, closed: { model.dismiss() })
        Task { await model.start() }
    }

    static func key(for event: NSEvent) -> AnswerModel.Key? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: return modifiers.isEmpty ? .copy : modifiers == .command ? .replace : nil
        case kVK_Escape: return modifiers.isEmpty ? .cancel : nil
        default: return modifiers == .command && event.charactersIgnoringModifiers == "j" ? .chat : nil
        }
    }
}

struct AnswerView: View {
    @ObservedObject var model: AnswerModel
    let title: String
    let loading: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PaletteMark()
                Text(title).font(.system(size: 15, weight: .medium)).padding(.leading, 2)
                    .allowsHitTesting(false)
                Spacer()
                Button { model.finish { $0.settings() } } label: {
                    Image(systemName: "gearshape").font(.system(size: 18))
                        .frame(width: 30, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Settings (⌘,)").accessibilityLabel("Settings")
            }.modifier(PaletteHeader())
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottomTrailing) { operations }
        .modifier(PalettePanel())
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(loading).foregroundStyle(.secondary)
            }.padding(.bottom, PaletteBar.space)
        case .partial(let text), .done(let text):
            TextPreview(
                answerText(displayable(text), markdown: model.markdown, partial: running),
                inset: NSSize(width: 20, height: 4), selectable: true)
                .modifier(PaletteBarFade())
        case .failed(let message):
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 32).padding(.bottom, PaletteBar.space)
        }
    }

    private var operations: some View {
        HStack(spacing: 16) {
            if let problem = model.problem { Text(problem).foregroundStyle(.red).lineLimit(1).help(problem) }
            if case .done = model.state {
                action("Copy", "↩", .copy)
                if model.replaces { action("Replace Selection", "⌘ ↩", .replace) }
                if model.continues { action("Continue in Chat", "⌘ J", .chat) }
            }
            action(running ? "Cancel" : "Close", "esc", .cancel)
        }
        .modifier(PaletteBar())
    }

    private var running: Bool {
        switch model.state {
        case .loading, .partial: true
        case .done, .failed: false
        }
    }

    private func action(_ title: String, _ key: String, _ value: AnswerModel.Key) -> some View {
        Button { model.handle(value) } label: {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(key == "↩" ? .primary : .secondary)
                Keycap(key)
            }
        }
    }
}
