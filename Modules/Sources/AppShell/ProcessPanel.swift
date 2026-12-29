import Carbon
import CommandAPI
import SwiftUI

@MainActor public final class ProcessPanel<Item: ProcessItem>: NSObject, NSWindowDelegate {
    private var panel: KeyPanel?
    private var model: ProcessModel<Item>?
    private let settings: () -> Void

    public init(settings: @escaping () -> Void) { self.settings = settings }

    public func show(_ invocation: Invocation, ports: Bool, port: Int? = nil, notice: @escaping (String) -> Void) {
        hide()
        guard let window = KeyPanel.make(on: invocation.display) else { return }
        let model = ProcessModel<Item>(ports: ports, port: port, close: { [weak self] in self?.hide() }, notice: notice)
        window.delegate = self
        window.openSettings = { [weak self] in
            self?.hide()
            self?.settings()
        }
        window.onKey = { [weak self] event in self?.handle(event) ?? false }
        panel = window
        self.model = model
        window.present(ProcessView(model: model))
        model.reload(autoOpen: true)
    }

    public func hide() {
        model?.dismiss()
        model = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    public func windowDidResignKey(_ notification: Notification) { hide() }

    public func handle(key: UInt32, modifiers: UInt32) -> Bool {
        guard panel != nil, let event = KeyPanel.event(key: key, modifiers: modifiers) else { return false }
        return handle(event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let model else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = Int(event.keyCode)
        let marked = panel?.editor?.hasMarkedText() == true
        if flags == .command && key == kVK_ANSI_R && model.target == nil {
            if !marked && !model.busy && !event.isARepeat { model.message = ""; model.reload() }
            return true
        }
        guard flags.isEmpty else { return false }
        if key == kVK_Escape {
            if !marked && !event.isARepeat { model.back() }
            return true
        }
        guard !model.details else { return false }
        if marked { return [kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_UpArrow, kVK_DownArrow].contains(key) }
        switch key {
        case kVK_Return, kVK_ANSI_KeypadEnter: if !event.isARepeat { model.accept() }
        case kVK_UpArrow, kVK_DownArrow:
            if !event.isARepeat || model.target == nil { model.move(key == kVK_UpArrow ? -1 : 1) }
        case kVK_Tab where !model.showingPorts && model.target == nil:
            if !event.isARepeat { model.memory.toggle() }
        case kVK_Space where panel?.editor == nil && model.target == nil:
            if !event.isARepeat { model.showDetails() }
        default: return false
        }
        return true
    }
}

private struct ProcessView<Item: ProcessItem>: View {
    @ObservedObject var model: ProcessModel<Item>

    var body: some View {
        Group {
            if let item = model.target {
                if model.details {
                    ProcessDetails(item: item, back: model.back) { port in
                        model.open(port)
                    }
                } else { confirmation(item) }
            } else { list }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PalettePanel())
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack {
                if model.canGoBack { Button("Back", action: model.back) } else { PaletteMark() }
                SearchField(
                    query: Binding(get: { model.query }, set: { model.change(ports: model.ports, query: $0) }),
                    placeholder: model.showingPorts ? "Port, project or process" : "Process, PID or :port",
                    move: model.move, accept: model.accept, cancel: model.back)
                Picker("View", selection: Binding(get: { model.showingPorts }, set: { model.change(ports: $0, query: "") })) {
                    Text("Processes").tag(false)
                    Text("Ports").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button { model.message = ""; model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).help("Reload (⌘R)")
            }.modifier(PaletteHeader())
            if let error = model.refreshError {
                Text(error).font(.callout).foregroundStyle(.orange).padding(.horizontal).padding(.bottom, 6)
            } else if !model.message.isEmpty {
                Text(model.message).font(.callout).padding(.horizontal).padding(.bottom, 6)
            }
            if model.loading { ProgressView().frame(maxHeight: .infinity) }
            else if model.rows.isEmpty {
                ContentUnavailableView(empty, systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let rows = model.rows
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            // Keep the viewport anchored to ranks while the selected process moves between them.
                            ForEach(rows.indices, id: \.self) { index in
                                let item = rows[index]
                                Button { model.selection = item.id } label: { row(item) }
                                    .buttonStyle(.plain)
                            }
                        }.padding(.horizontal, 8)
                    }
                    .onChange(of: model.selection) { _, id in
                        if let index = rows.firstIndex(where: { $0.id == id }) { proxy.scrollTo(index) }
                    }
                    .onChange(of: model.memory) { proxy.scrollTo(0, anchor: .top) }
                    .onChange(of: model.query) { proxy.scrollTo(0, anchor: .top) }
                }
            }
            Divider()
            HStack {
                if !model.showingPorts {
                    Picker("Sort", selection: $model.memory) {
                        Text("CPU").tag(false)
                        Text("Memory (RSS)").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                Spacer()
                if let item = model.selected, model.refreshError == nil {
                    if let reason = item.restriction { Text(reason).foregroundStyle(.secondary) }
                    else {
                        Button("Details", action: model.showDetails)
                        Button("Force…") { model.prepare(force: true) }
                        Button(item.isApp ? "Quit  ↩" : "Terminate  ↩") { model.prepare() }
                    }
                }
            }.padding(.horizontal, 18).frame(height: 50)
        }.disabled(model.busy)
    }

    private var empty: String {
        if model.refreshError != nil { return "Couldn’t refresh. Retry with ⌘R." }
        switch model.filter {
        case .invalid: return "Enter a TCP port from 1 to 65535"
        case .number(let port): return model.message.isEmpty ? "No visible TCP listener on \(port)" : "No results"
        default: return "No matches"
        }
    }

    private func row(_ item: Item) -> some View {
        HStack(spacing: 12) {
            if let port = item.port {
                Text(":\(String(port))").monospacedDigit().frame(width: 58, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.name).fontWeight(.medium)
                    Text("PID \(String(item.pid))").foregroundStyle(.secondary)
                    if item.restriction != nil { Image(systemName: "lock").foregroundStyle(.secondary) }
                }
                Text(((item.directory ?? item.path) as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
            }
            Spacer()
            if let port = item.port {
                Text(item.listeners[port, default: []].joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(String(format: "%.1f%%", item.cpu)).frame(width: 76, alignment: .trailing)
                Text(ByteCountFormatter.string(fromByteCount: item.memory, countStyle: .binary))
                    .frame(width: 90, alignment: .trailing).help("Resident memory (RSS)")
            }
        }.lineLimit(1).monospacedDigit().padding(.horizontal, 12).frame(height: 46)
            .background(.primary.opacity(model.selection == item.id ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
    }

    private func confirmation(_ item: Item) -> some View {
        let action = model.force ? (item.isApp ? "Force Quit" : "Force Kill") : (item.isApp ? "Quit" : "Terminate")
        let suffix = item.port.map { " on TCP \($0)" } ?? ""
        let others = item.listeners.keys.filter { $0 != item.port }.sorted().map(String.init)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("PID \(String(item.pid))", systemImage: "terminal")
                Spacer()
                Button(model.force ? "Use Normal Quit" : "Force…") {
                    model.confirms = false
                    model.force.toggle()
                }
                Button("Details", action: model.showDetails)
            }.modifier(PaletteHeader())
            VStack(alignment: .leading, spacing: 6) {
                Text(((item.directory ?? item.path) as NSString).abbreviatingWithTildeInPath)
                    .font(.headline).lineLimit(2).truncationMode(.middle)
                if let port = item.port { Text(item.listeners[port, default: []].joined(separator: ", ")) }
                if !others.isEmpty { Text("Also listening on TCP " + others.joined(separator: ", ")).lineLimit(2) }
                if model.force || !item.isApp { Text("Unsaved work may be lost.").foregroundStyle(.orange) }
            }.padding(.horizontal, 18)
            ConfirmationView(
                message: "\(action) \(item.name)\(suffix)?", action: action, symbol: "stop.circle",
                confirms: model.confirms, accept: model.submit, cancel: model.back)
            if model.busy { ProgressView().controlSize(.small).padding() }
            else {
                Text("↑ ↓  Select     ↩  Choose     esc  Cancel")
                    .font(.callout).foregroundStyle(.secondary).padding(18)
            }
        }.disabled(model.busy)
    }
}

private struct ProcessDetails<Item: ProcessItem>: View {
    let item: Item
    let back: () -> Void
    let open: (Int) -> Void
    @State private var section = 0
    @State private var query = ""
    @State private var values = [String]()
    @State private var status = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Back", action: back)
                Text("\(item.name) · PID \(String(item.pid))").lineLimit(1)
                Spacer()
                Picker("Details", selection: $section) {
                    Text("Overview").tag(0)
                    Text("Connections").tag(1)
                    Text("Open Files").tag(2)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }.modifier(PaletteHeader())
            if section != 0 { TextField("Filter", text: $query).padding(.horizontal) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if section == 0 {
                        Text("Executable").foregroundStyle(.secondary)
                        value(item.path)
                        Text("Working Directory").foregroundStyle(.secondary)
                        value(item.directory ?? "Unavailable")
                        Text("TCP Listeners").foregroundStyle(.secondary)
                        if item.listeners.isEmpty { Text("None visible") }
                        ForEach(item.listeners.keys.sorted(), id: \.self) { port in
                            Button("Inspect Port \(String(port))") { open(port) }
                            ForEach(item.listeners[port, default: []], id: \.self) { value($0) }
                        }
                    } else {
                        if !status.isEmpty { Text(status) }
                        ForEach(values.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) {
                            value($0)
                        }
                    }
                }.padding(18)
            }
        }.task(id: section) {
            values = []
            query = ""
            guard section != 0 else { return }
            status = "Loading…"
            do {
                let result = try await item.inspect(connections: section == 1)
                guard !Task.isCancelled else { return }
                values = result
                status = values.isEmpty ? "None visible" : ""
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }

    private func value(_ text: String) -> some View {
        HStack {
            Text(text).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            Spacer()
            if text.hasPrefix("/") {
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: text)]) }
            }
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }
}
