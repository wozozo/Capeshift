import Carbon
import CommandAPI
import SwiftUI

@MainActor public final class SnippetPanel: NSObject, NSWindowDelegate {
    private let actions: SnippetActions
    private var panel: KeyPanel?
    private var model: SnippetModel?

    public init(_ actions: SnippetActions) { self.actions = actions }

    public func show(_ invocation: Invocation) {
        if panel != nil { return hide() }
        guard let window = KeyPanel.make(on: invocation.display) else { return }
        let model = SnippetModel(actions, invocation: invocation) { [weak self] in self?.hide() }
        window.delegate = self
        window.openSettings = { model.finish { $0.settings() } }
        window.onKey = { [weak window] event in
            guard let window else { return false }
            return Self.handle(event, in: window, model)
        }
        panel = window
        self.model = model
        window.present(SnippetView(model: model))
    }

    public func hide() {
        let old = panel
        panel = nil
        model?.dismiss()
        model = nil
        old?.delegate = nil
        old?.orderOut(nil)
        old?.contentView = nil
    }

    public func windowDidResignKey(_ notification: Notification) { hide() }

    /// Global shortcuts never reach the panel as key events, so they arrive here as a Carbon key and modifiers.
    public func handle(key: UInt32, modifiers: UInt32) -> Bool {
        guard let panel, let model, let event = KeyPanel.event(key: key, modifiers: modifiers),
            let key = Self.key(for: event)
        else { return false }
        // An unfinished conversion blocks the action, but the global shortcut must not run instead.
        if panel.editor?.hasMarkedText() != true { model.handle(key) }
        return true
    }

    private static func handle(_ event: NSEvent, in window: KeyPanel, _ model: SnippetModel) -> Bool {
        let key = key(for: event)
        // The key that opened this panel may still be held down, so only the arrows repeat.
        if event.isARepeat {
            return key != nil || [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode))
        }
        guard let key else { return false }
        model.handle(key)
        return true
    }

    /// The search field handles plain keys.
    private static func key(for event: NSEvent) -> SnippetModel.Key? {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return nil }
        if [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) { return .copy }
        // The command modifier gives the Latin letter in every input mode.
        switch event.characters(byApplyingModifiers: .command)?.lowercased() {
        case "n": return .create
        case "e": return .edit
        default: return nil
        }
    }
}

private struct SnippetView: View {
    @ObservedObject var model: SnippetModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PaletteMark()
                SearchField(
                    query: $model.query, placeholder: "Search snippets",
                    move: { model.handle($0 < 0 ? .up : .down) }, accept: { model.handle(.accept) },
                    cancel: { model.handle(.cancel) })
                    .padding(.leading, 2).frame(height: 24).offset(y: 1)
                Button(action: settings) {
                    Image(systemName: "gearshape").font(.system(size: 18))
                        .frame(width: 30, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Settings (⌘,)").accessibilityLabel("Settings")
            }.modifier(PaletteHeader())
            list.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottomTrailing) { operations }
        .modifier(PalettePanel())
    }

    private func settings() { model.finish { $0.settings() } }

    @ViewBuilder private var list: some View {
        if model.entries.isEmpty && model.query.isEmpty {
            ContentUnavailableView {
                Label("No Snippets", systemImage: "text.quote")
            } actions: {
                Button("New Snippet") { model.handle(.create) }
                Button("Import…", action: settings)
            }
        } else if model.entries.isEmpty {
            ContentUnavailableView("No Results", systemImage: "magnifyingglass")
        } else {
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.entries) { snippet in
                                Button { model.selection = snippet.id } label: {
                                    PaletteRow(
                                        title: snippet.name, symbol: "text.quote",
                                        active: snippet.id == model.selection, detail: snippet.keyword)
                                }
                                .buttonStyle(.plain)
                                .simultaneousGesture(TapGesture(count: 2).onEnded { model.handle(.accept) })
                                .modifier(PaletteBarRow(id: snippet.id))
                            }
                        }.padding(.top, 6).padding(.bottom, PaletteBar.space)
                    }
                    .scrollIndicators(.never).padding(.horizontal, 8)
                    .onChange(of: model.selection) { _, id in if let id { proxy.reveal(id) } }
                }.frame(width: 300)
                Divider()
                if let snippet = model.selected {
                    TextPreview(text: displayable(snippet.text)).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.modifier(PaletteBarFade())
        }
    }

    private var operations: some View {
        HStack(spacing: 16) {
            if model.selected != nil {
                action("Paste", "↩", .accept)
                action("Copy", "⌘ ↩", .copy)
            }
            action("New", "⌘ N", .create)
            if model.selected != nil { action("Edit", "⌘ E", .edit) }
        }
        .modifier(PaletteBar())
    }

    private func action(_ title: String, _ key: String, _ value: SnippetModel.Key) -> some View {
        Button { model.handle(value) } label: {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(key == "↩" ? .primary : .secondary)
                Keycap(key)
            }
        }
    }
}
