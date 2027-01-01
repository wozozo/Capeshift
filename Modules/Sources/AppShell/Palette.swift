import Combine
import CommandAPI
import Controls
import SwiftUI

@MainActor public final class Palette {
    private let host: PanelHost
    private let updates = PassthroughSubject<String?, Never>()

    public func refresh(warning: String?) { updates.send(warning) }
    public var search: (String, Value) -> [Candidate] = { _, _ in [] }
    public var key: (String) -> String? = { _ in nil }
    /// A line about the query that can’t be selected, such as why it has no result yet.
    public var status: (String) -> String? = { _ in nil }
    /// Called when the query changes.
    public var typed: (String) -> Void = { _ in }
    public var run: (Candidate, Invocation) -> Void = { _, _ in }
    public var configure: (String?) -> Void = { _ in }
    /// Opens the shortcuts that the warning is about.
    public var resolve: () -> Void = {}
    public init(_ host: PanelHost, search: @escaping (String, Value) -> [Candidate]) {
        self.host = host
        self.search = search
    }

    /// Opens the palette for all commands, or closes the open one.
    public func toggle(_ invocation: Invocation, warning: String?, webEnabled: Bool, startInEnglish: Bool) {
        if host.isOpen(self) { return hide() }
        open(.none, invocation, warning: warning, webEnabled: webEnabled, startInEnglish: startInEnglish)
    }

    /// Shows the commands for the value.
    public func show(_ value: Value, _ invocation: Invocation, webEnabled: Bool, startInEnglish: Bool) {
        open(value, invocation, warning: nil, webEnabled: webEnabled, startInEnglish: startInEnglish)
    }

    /// Shows only the choices for the query. `scope` names them in the search field.
    public func choose(
        _ scope: String, _ invocation: Invocation, warning: String?, startInEnglish: Bool,
        choices: @escaping (String) -> [Candidate], emptyMessage: @escaping () -> String?
    ) {
        open(
            .none, invocation, warning: warning, webEnabled: true, startInEnglish: startInEnglish, scope: scope,
            choices: choices, emptyMessage: emptyMessage)
    }

    private func open(
        _ value: Value, _ invocation: Invocation, warning: String?, webEnabled: Bool, startInEnglish: Bool,
        scope: String? = nil, choices: ((String) -> [Candidate])? = nil,
        emptyMessage: @escaping () -> String? = { nil }
    ) {
        guard let window = KeyPanel.make(on: invocation.display) else { return }
        window.openSettings = { [weak self] in
            self?.hide()
            self?.configure(nil)
        }
        let content = PaletteView(
            value: value, warning: warning, webEnabled: webEnabled, scope: scope, updates: updates,
            search: choices.map { rows in { query, _ in rows(query) } } ?? search, shortcut: key,
            status: choices == nil ? status : { _ in emptyMessage() }, typed: choices == nil ? typed : { _ in },
            execute: { [weak self] item in
                self?.hide()
                self?.run(item, invocation)
            }, dismiss: { [weak self] in self?.hide() },
            settings: { [weak self] id in
                self?.hide()
                self?.configure(id)
            },
            resolve: { [weak self] in
                self?.hide()
                self?.resolve()
            })
        showPanelWithShadow(window, cornerRadius: 28, duration: 0.15) {
            host.open(self, window, content: content)
        }
        if startInEnglish { window.selectEnglish() }
    }

    public func hide() { host.close(self) }

    /// The row to select after the results change. The first row stays selected, so a new answer above it is used.
    static func selection(_ index: Int, on id: String?, in items: [Candidate], scoped: Bool = false) -> Int {
        if scoped { return items.firstIndex { $0.id == id } ?? -1 }
        return index == 0 ? 0 : items.firstIndex { $0.id == id } ?? 0
    }
}

private struct PaletteView: View {
    @State var value: Value
    @State var warning: String?
    let webEnabled: Bool
    let scope: String?
    let updates: PassthroughSubject<String?, Never>
    let search: (String, Value) -> [Candidate]
    let shortcut: (String) -> String?
    let status: (String) -> String?
    let typed: (String) -> Void
    let execute: (Candidate) -> Void
    let dismiss: () -> Void
    let settings: (String?) -> Void
    let resolve: () -> Void
    @State private var query = ""
    @State private var index = 0
    @State private var items = [Candidate]()
    @State private var message: String?
    @State private var actions = false
    @State private var configureSelected = false
    private var grouped: Bool { query.isEmpty && value.kind == .none }
    private var current: Candidate? { items.indices.contains(index) ? items[index] : nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PaletteMark()
                if value.kind == .image {
                    Button {
                        value = .none
                        reload()
                    } label: {
                        Label("Screenshot  ×", systemImage: "photo").font(.callout)
                            .padding(6).background(.primary.opacity(0.08), in: .rect(cornerRadius: 8))
                    }.buttonStyle(.plain)
                }
                SearchField(
                    query: $query,
                    placeholder: scope ?? (webEnabled && value.kind == .none
                        ? "Search apps, commands, and the web" : "Search apps and commands"),
                    move: move, accept: accept, cancel: escape)
                    .padding(.leading, 2).frame(height: 24).offset(y: 1)
                PaletteSettingsButton { settings(nil) }
            }.modifier(PaletteHeader())
            if let warning {
                Button(warning, action: resolve).buttonStyle(.link).font(.callout).padding(.top, 8)
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 8)
            }
            if actions, let current {
                VStack(spacing: 0) {
                    section("Actions for \(current.info.title)")
                    Button { run(current) } label: {
                        PaletteRow(title: "Run", symbol: "play", active: !configureSelected)
                    }
                    Button { settings(current.allowsShortcut ? current.id : nil) } label: {
                        PaletteRow(
                            title: current.allowsShortcut ? "Assign Shortcut" : "Open Settings",
                            symbol: "keyboard", active: configureSelected)
                    }
                    Spacer()
                }.buttonStyle(.plain).padding(.horizontal, 8)
            } else if items.isEmpty && message != nil {
                Spacer()
            } else if items.isEmpty {
                ContentUnavailableView(
                    "No Results", systemImage: "magnifyingglass",
                    description: Text("Try another name or keyword."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                                VStack(spacing: 0) {
                                    if item.card != nil {
                                        section("Calculator")
                                    } else if offset == 1 && items[0].card != nil {
                                        section("Search Results").padding(.top, 4)
                                    } else if offset == 0 {
                                        section(scope ?? (grouped ? (item.icon == nil ? "Commands" : "Applications")
                                            : value.kind == .image ? "Image Actions" : "Search Results"))
                                    } else if grouped && item.icon != nil && items[offset - 1].icon == nil {
                                        section("Applications").padding(.top, 4)
                                    }
                                    Button { run(item) } label: {
                                        if let card = item.card {
                                            PaletteCard(card: card, active: index == offset)
                                        } else {
                                            PaletteRow(
                                                title: item.info.title, symbol: item.info.symbol,
                                                active: index == offset, icon: item.icon, shortcut: shortcut(item.id))
                                        }
                                    }.buttonStyle(.plain)
                                }.modifier(PaletteBarRow(id: item.id))
                            }
                        }.padding(.bottom, PaletteBar.space)
                    }.scrollIndicators(.never).padding(.horizontal, 8)
                        .modifier(PaletteBarFade())
                        .onChange(of: current?.id) { _, id in
                            guard let id else { return }
                            if index == 0 { proxy.scrollTo(id, anchor: .top) } else { proxy.reveal(id) }
                        }
                }
            }
        }
        .overlay(alignment: .bottomTrailing) { if let current { operations(current) } }
        .modifier(PalettePanel())
        .onAppear { reload() }
        .onReceive(updates) { notice in
            guard value.kind == .none else { return }
            warning = notice
            let selected = current?.id
            find()
            index = Palette.selection(index, on: selected, in: items, scoped: scope != nil)
            if current == nil { actions = false }
        }
        .onChange(of: query) { _, _ in reload() }
    }

    private func operations(_ current: Candidate) -> some View {
        HStack(spacing: 18) {
            Button(action: accept) {
                HStack(spacing: 8) {
                    Text(actions && configureSelected ? "Settings" :
                        current.verb ?? (current.icon == nil ? "Run" : "Open"))
                    Keycap("↩")
                }
            }
            if current.allowsShortcut || current.info.input == .image {
                Button {
                    configureSelected = false
                    actions.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Text(actions ? "Back" : "Actions").foregroundStyle(.secondary)
                        Keycap("⌘ K")
                    }
                }.keyboardShortcut("k")
            }
        }
        .modifier(PaletteBar())
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8).frame(height: 26)
    }

    private func find() {
        items = search(query, value)
        message = value.kind == .none ? status(query) : nil
    }
    private func reload() {
        if value.kind == .none { typed(query) }
        find()
        index = 0
        actions = false
    }
    private func move(_ delta: Int) {
        if actions {
            configureSelected.toggle()
            return
        }
        guard !items.isEmpty else { return }
        if index < 0 { index = delta > 0 ? 0 : items.count - 1 }
        else { index = (index + delta + items.count) % items.count }
    }
    private func accept() {
        guard let current else { return }
        if actions && configureSelected {
            settings(current.allowsShortcut ? current.id : nil)
        } else {
            run(current)
        }
    }
    private func run(_ item: Candidate) {
        if let fill = item.fill { query = fill } else { execute(item) }
    }
    private func escape() {
        if actions { actions = false } else if scope == nil && !query.isEmpty { query = "" } else { dismiss() }
    }
}

struct PalettePanel: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .modifier(PaletteSurface())
            .clipShape(.rect(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(
                .white.opacity(scheme == .dark ? 0.19 : 0.65), lineWidth: 0.75))
    }
}

/// The buttons floating over the bottom of the list.
struct PaletteBar: ViewModifier {
    /// The height that the buttons take at the bottom edge.
    static let space: CGFloat = 52

    func body(content: Content) -> some View {
        let bar = content.buttonStyle(.plain).font(.system(size: 12.5)).fixedSize()
            .padding(.leading, 16).padding(.trailing, 12).frame(height: 36)
        Group {
            if #available(macOS 26, *) {
                bar.glassEffect(.regular, in: .capsule)
            } else {
                bar.background(.regularMaterial, in: .capsule)
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
            }
        }
        // A click between the buttons must not reach the row under them.
        .contentShape(.capsule).onTapGesture {}
        .padding(8)
    }
}

/// A row of a list that runs under the floating buttons. The list ends with a padding of their height:
/// content margins or a safe area inset would take the clicks on the rows at the bottom edge.
struct PaletteBarRow<ID: Hashable>: ViewModifier {
    let id: ID

    func body(content: Content) -> some View {
        content
            .background { Color.clear.id(PaletteBarTarget(id: id)).padding(.bottom, -PaletteBar.space) }
            .id(id)
    }
}

/// The area of a row and as much below it as the buttons take.
private struct PaletteBarTarget<ID: Hashable>: Hashable { let id: ID }

extension ScrollViewProxy {
    /// Scrolls a `PaletteBarRow` into view above the floating buttons.
    @MainActor func reveal(_ id: some Hashable) {
        // A row far away is only built by this first step, and its target with it.
        scrollTo(id)
        Task { @MainActor in scrollTo(PaletteBarTarget(id: id)) }
    }
}

/// Fades out what runs under the floating buttons at the bottom edge.
struct PaletteBarFade: ViewModifier {
    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0.15)], startPoint: .top, endPoint: .bottom)
                    .frame(height: PaletteBar.space)
            }
        }
    }
}

/// The row with the search field. Dragging the space around the field moves the panel.
struct PaletteHeader: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.leading, 16).padding(.trailing, 14).frame(height: 64).background { PanelHandle() }
    }
}

/// The mark beside a search field.
struct PaletteMark: View {
    var body: some View {
        Image(nsImage: .capeshiftMark).resizable().frame(width: 22, height: 22)
            .foregroundStyle(.secondary).accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// The button at the end of a header that opens the settings.
struct PaletteSettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape").font(.system(size: 18))
                .frame(width: 30, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Settings (⌘,)").accessibilityLabel("Settings")
    }
}

struct PaletteSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @AppStorage(Appearance.transparencyKey) private var transparency = Appearance.defaultTransparency

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        // Keep some tint even at maximum transparency so text stays legible over bright windows.
        let amount = opaque ? 0 : transparency * (dark ? 0.72 : 0.9)
        content
            .background(Color(white: dark ? 0.035 : 0.96).opacity(1 - amount))
            .background {
                if amount > 0 { PaletteMaterial() }
            }
    }
}

struct PaletteSelection: ViewModifier {
    let active: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8).frame(height: 38).contentShape(Rectangle())
            .background(.primary.opacity(active ? 0.1 : hovered ? 0.05 : 0), in: .rect(cornerRadius: 10))
            .onHover { hovered = $0 }
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct PaletteMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct PaletteRow: View {
    let title: String
    let symbol: String
    let active: Bool
    var swatch: Color?
    var icon: URL?
    var shortcut: String?
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            if let swatch {
                ColorSwatch(color: swatch, radius: 4).frame(width: 18, height: 18).frame(width: 22)
            } else if let icon {
                Image(nsImage: NSWorkspace.shared.icon(forFile: icon.path))
                    .resizable().frame(width: 24, height: 24).frame(width: 22)
            } else {
                CommandIcon(symbol: symbol, size: 22)
            }
            Text(title).font(.system(size: 13.5)).lineLimit(1)
            Spacer()
            if let shortcut { Keycap(shortcut) }
            if let detail { Text(detail).font(.system(size: 12)).monospacedDigit() }
            if active {
                Image(systemName: "return").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .modifier(PaletteSelection(active: active))
    }
}

struct Keycap: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(text.split(separator: " ").enumerated()), id: \.offset) { _, key in
                Text(String(key)).font(.system(size: 12))
                    .padding(.horizontal, 5).frame(minWidth: key == "↩" ? 24 : 18, minHeight: 18)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.foreground.opacity(0.22)))
            }
        }
    }
}
