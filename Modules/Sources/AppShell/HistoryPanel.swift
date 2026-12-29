import Carbon
import CommandAPI
import ImageIO
import SwiftUI

@MainActor public final class HistoryPanel: NSObject, NSWindowDelegate {
    private let actions: HistoryActions
    private var panel: KeyPanel?
    private var model: HistoryModel?

    public init(_ actions: HistoryActions) { self.actions = actions }

    /// The notice explains why new copies aren’t being saved.
    public func show(_ invocation: Invocation, notice: String?, deleting: Bool = false) {
        if panel != nil {
            hide()
            if !deleting { return }
        }
        guard let window = KeyPanel.make(on: invocation.display) else { return }
        let model = HistoryModel(actions, invocation: invocation) { [weak self] in self?.hide() }
        let settings = { [weak self] in
            self?.hide()
            self?.actions.settings()
        }
        window.delegate = self
        window.openSettings = settings
        window.onKey = { [weak window] event in
            guard let window else { return false }
            return Self.handle(event, in: window, model)
        }
        panel = window
        self.model = model
        window.present(HistoryView(model: model, notice: notice, settings: settings))
        Task {
            if deleting { await model.handle(.deleteEntries) } else { await model.reload() }
        }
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

    /// Shows entries recorded while the panel is open.
    public func refresh() {
        guard let model, model.mode == .list else { return }
        Task { await model.reload() }
    }

    public func windowDidResignKey(_ notification: Notification) { hide() }

    /// Global shortcuts never reach the panel as key events, so they arrive here as a Carbon key and modifiers.
    public func handle(key: UInt32, modifiers: UInt32) -> Bool {
        guard let panel, let model, let event = KeyPanel.event(key: key, modifiers: modifiers),
            let key = Self.key(for: event, in: panel, model)
        else { return false }
        // An unfinished conversion blocks the action, but the global shortcut must not run instead.
        if panel.editor?.hasMarkedText() != true { Task { await model.handle(key) } }
        return true
    }

    private static func handle(_ event: NSEvent, in window: KeyPanel, _ model: HistoryModel) -> Bool {
        let key = key(for: event, in: window, model)
        // The Return that opened this panel may still be held down.
        if event.isARepeat, key != .up, key != .down {
            return key != nil || model.mode != .list || [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode))
        }
        guard let key else { return model.mode != .list }
        Task { await model.handle(key) }
        return true
    }

    /// The search field handles plain keys while the list is visible.
    private static func key(for event: NSEvent, in window: KeyPanel, _ model: HistoryModel) -> HistoryModel.Key? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            return modifiers == .command ? .copy : modifiers.isEmpty && model.mode != .list ? .accept : nil
        case kVK_UpArrow where modifiers.isEmpty && model.mode != .list: return .up
        case kVK_DownArrow where modifiers.isEmpty && model.mode != .list: return .down
        case kVK_Escape where modifiers.isEmpty && model.mode != .list: return .cancel
        default: break
        }
        // The command modifier gives the Latin letter in every input mode.
        guard event.characters(byApplyingModifiers: .command)?.lowercased() == "x" else { return nil }
        if modifiers == [.command, .shift] { return .deleteEntries }
        let selecting = (window.editor?.selectedRange().length ?? 0) > 0
        return modifiers == .command && !selecting ? .delete : nil
    }
}

private struct HistoryView: View {
    @ObservedObject var model: HistoryModel
    let notice: String?
    let settings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if model.mode == .list {
                    PaletteMark()
                    SearchField(
                        query: $model.query, placeholder: "Search clipboard history",
                        move: { send($0 < 0 ? .up : .down) }, accept: { send(.accept) }, cancel: { send(.cancel) })
                        .padding(.leading, 2).frame(height: 24).offset(y: 1)
                } else {
                    Image(systemName: "trash")
                        .font(.system(size: 18, weight: .medium)).frame(width: 22).foregroundStyle(.secondary)
                    Text("Delete Entries").font(.system(size: 18))
                    Spacer()
                }
                Button(action: settings) {
                    Image(systemName: "gearshape").font(.system(size: 18))
                        .frame(width: 30, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Settings (⌘,)").accessibilityLabel("Settings")
            }.modifier(PaletteHeader())
            if let notice {
                Button("\(notice). Open Settings", action: settings)
                    .buttonStyle(.link).font(.callout).padding(.vertical, 8)
            }
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red).padding(.vertical, 8)
            }
            Group {
                switch model.mode {
                case .list: list
                case .periods: periods
                case .confirm(let period, let ids): confirmation(period, ids)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottomTrailing) { operations }
        .modifier(PalettePanel())
        .onChange(of: model.query) { _, _ in Task { await model.reload() } }
    }

    private func send(_ key: HistoryModel.Key) { Task { await model.handle(key) } }

    @ViewBuilder private var list: some View {
        if model.entries.isEmpty {
            ContentUnavailableView(
                model.query.isEmpty ? "No Clipboard History" : "No Results",
                systemImage: model.query.isEmpty ? "list.clipboard" : "magnifyingglass")
        } else {
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.entries) { entry in
                                Button { model.selection = entry.id } label: {
                                    PaletteRow(
                                        title: entry.title, symbol: entry.isImage ? "photo" : "doc.text",
                                        active: entry.id == model.selection,
                                        swatch: entry.isSingleLine && !entry.isImage ? clipboardColor(entry.title) : nil)
                                }
                                .buttonStyle(.plain)
                                .simultaneousGesture(TapGesture(count: 2).onEnded { send(.accept) })
                                .modifier(PaletteBarRow(id: entry.id))
                            }
                        }.padding(.top, 6).padding(.bottom, PaletteBar.space)
                    }
                    .scrollIndicators(.never).padding(.horizontal, 8)
                    .onChange(of: model.selection) { _, id in if let id { proxy.reveal(id) } }
                }.frame(width: 300)
                Divider()
                if let entry = model.selected {
                    HistoryDetail(entry: entry, load: model.actions.content)
                }
            }.modifier(PaletteBarFade())
        }
    }

    private var periods: some View {
        VStack(spacing: 0) {
            ForEach(ClipboardPeriod.allCases, id: \.self) { period in
                let count = model.counts[period, default: 0]
                Button { Task { await model.choose(period) } } label: {
                    PaletteRow(
                        title: period.title, symbol: period == .all ? "trash" : "clock",
                        active: period == model.period, detail: "\(count)")
                }
                .buttonStyle(.plain).disabled(count == 0).opacity(count == 0 ? 0.4 : 1)
            }
            Spacer()
        }.padding(8)
    }

    private func confirmation(_ period: ClipboardPeriod, _ ids: [Int64]) -> some View {
        let entries = ids.count == 1 ? "1 entry" : "\(ids.count) entries"
        let target = period == .all ? "all \(entries)" : "\(entries) from the \(period.title.lowercased())"
        return ConfirmationView(
            message: "Delete \(target)? This can’t be undone.", action: "Delete", symbol: "trash",
            confirms: model.confirmsDeletion, accept: { Task { await model.delete(ids) } }, cancel: { send(.cancel) })
    }

    private var operations: some View {
        HStack(spacing: 16) {
            switch model.mode {
            case .list:
                if model.selected != nil {
                    action("Paste", "↩", .accept)
                    action("Copy", "⌘ ↩", .copy)
                    action("Delete", "⌘ X", .delete)
                }
                action("Delete Entries…", "⇧ ⌘ X", .deleteEntries)
            case .periods:
                if model.period != nil { action("Choose", "↩", .accept) }
                action("Back", "esc", .cancel)
            case .confirm:
                action(model.confirmsDeletion ? "Delete" : "Cancel", "↩", .accept)
                action("Back", "esc", .cancel)
            }
        }
        .modifier(PaletteBar())
    }

    private func action(_ title: String, _ key: String, _ value: HistoryModel.Key) -> some View {
        Button { send(value) } label: {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(key == "↩" ? .primary : .secondary)
                Keycap(key)
            }
        }
    }
}

private struct HistoryDetail: View {
    private enum Preview {
        case text(String)
        case color(Color, String)
        case image(CGImage)
        case unavailable
    }

    let entry: ClipboardEntry
    let load: (Int64) async throws -> ClipboardContent?
    @State private var preview: Preview?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if let name { Text(name).lineLimit(1) }
                Spacer()
                Text(entry.date, format: .relative(presentation: .named))
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 14).frame(height: 30)
            Divider()
            Group {
                switch preview {
                case .text(let text): TextPreview(text: text)
                case .color(let color, let text):
                    VStack(spacing: 14) {
                        ColorSwatch(color: color, radius: 10)
                        Text(text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    }.padding(18).padding(.bottom, PaletteBar.space)
                case .image(let image):
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: CGFloat(image.width), maxHeight: CGFloat(image.height)).padding(14)
                        .padding(.bottom, PaletteBar.space - 14)
                case .unavailable: Text("Preview unavailable").foregroundStyle(.secondary)
                case nil: Color.clear
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: entry.id) {
            let next = await read()
            if !Task.isCancelled { preview = next }
        }
    }

    private var name: String? {
        entry.source.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { FileManager.default.displayName(atPath: $0.path) }
    }

    private func read() async -> Preview {
        switch try? await load(entry.id) {
        case .text(let text):
            if let color = clipboardColor(text) { return .color(color, text) }
            return .text(await Task.detached { displayable(text) }.value)
        case .image(let png, _, _):
            let image = await Task.detached(priority: .userInitiated) { thumbnail(png) }.value
            return image.map { .image($0) } ?? .unavailable
        case nil: return .unavailable
        }
    }
}

private func thumbnail(_ data: Data) -> CGImage? {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1000,
        kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateWithData(data as CFData, nil).flatMap {
        CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary)
    }
}
