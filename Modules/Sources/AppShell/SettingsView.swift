import SwiftUI

/// The spacing of the settings window. Every page takes it from here.
private enum SettingsLayout {
    /// Added above and below every row of a card.
    static let row: CGFloat = 5
    static let header = EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 0)
    static let icon: CGFloat = 24
    static let iconGap: CGFloat = 10
    static let sidebarRow: CGFloat = 2
}

struct SettingsView<Content: View>: View {
    @ObservedObject var navigation: SettingsNavigation
    let issues: [String]
    @ViewBuilder let content: (SettingsPage, String?) -> Content
    @State private var query = ""
    @State private var match: SettingsMatch?
    @State private var highlighted: String?
    @State private var collapsedPage: SettingsPage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
                .searchable(text: $query, placement: .sidebar, prompt: "Search apps and settings")
                .background {
                    Button("Find", action: focusSearch).keyboardShortcut("f").hidden()
                }
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(220)
        } detail: {
            detail(navigation.page)
                .coordinateSpace(name: "settingsDetail")
                .overlay {
                    GeometryReader { geometry in
                        Rectangle().fill(.regularMaterial)
                            .overlay(Color(nsColor: .textBackgroundColor).opacity(0.8))
                            .frame(height: geometry.safeAreaInsets.top)
                            .overlay(alignment: .bottom) { Divider() }
                            .offset(y: -geometry.safeAreaInsets.top)
                    }
                    .allowsHitTesting(false)
                }
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button("Back", systemImage: "chevron.left", action: navigation.goBack)
                            .keyboardShortcut("[").disabled(!navigation.canGoBack)
                        Button("Forward", systemImage: "chevron.right", action: navigation.goForward)
                            .keyboardShortcut("]").disabled(!navigation.canGoForward)
                    }
                    pageTitle
                }
        }
        .frame(minWidth: 720, minHeight: 460)
    }

    /// The page's name where the window's would be. The window keeps its own for Mission Control and the Dock.
    @ToolbarContentBuilder private var pageTitle: some ToolbarContent {
        let visible = collapsedPage == navigation.page
        let title = ToolbarItem(placement: .navigation) {
            Text(navigation.page.rawValue).font(.title2).fixedSize()
                .offset(y: visible || reduceMotion ? 0 : 10)
                .opacity(visible ? 1 : 0)
                .animation(visible ? .easeOut(duration: 0.35) : nil, value: visible)
                .accessibilityHidden(!visible).accessibilityAddTraits(.isHeader)
        }
        // The space keeps a page's own items at the right edge.
        if #available(macOS 26, *) {
            title.sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
        } else {
            title
            ToolbarItem { Spacer() }
        }
    }

    // A search can stay presented after focus moves to a setting. searchFocused requires macOS 15.
    private func focusSearch() {
        func field(in view: NSView) -> NSSearchField? {
            if let search = view as? NSSearchField { return search }
            for child in view.subviews {
                if let search = field(in: child) { return search }
            }
            return nil
        }
        if let content = NSApp.keyWindow?.contentView { field(in: content)?.selectText(nil) }
    }

    // One list for both states, because replacing it takes the focus from the search field.
    private var sidebar: some View {
        let searching = !query.allSatisfy(\.isWhitespace)
        let matches = SettingsPage.matches(query, shortcuts: navigation.shortcuts)
        return List(
            selection: Binding(
                get: { searching ? match : SettingsMatch(page: navigation.page, setting: nil) },
                set: {
                    if let next = $0 { open(next) }
                })
        ) {
            if searching {
                ForEach(matches) { item in
                    row(item)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded {
                            // Clicking the selected result again need not change the List selection.
                            if match == item { open(item) }
                        })
                }
            } else {
                Section { pages(SettingsPage.main) }
                Section { pages(SettingsPage.features) }
            }
        }
        .overlay { if searching && matches.isEmpty { ContentUnavailableView.search(text: query) } }
        .onChange(of: query) {
            match = nil
            highlighted = nil
        }
        .task(id: highlighted) {
            guard highlighted != nil else { return }
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            highlighted = nil
        }
    }

    private func open(_ item: SettingsMatch) {
        match = item
        highlighted = item.target
        navigation.open(item.page)
        navigation.target = item.target
    }

    private func pages(_ pages: [SettingsPage]) -> some View {
        ForEach(pages.map { SettingsMatch(page: $0, setting: nil) }) { row($0) }
    }

    private func row(_ item: SettingsMatch) -> some View {
        HStack(spacing: SettingsLayout.iconGap) {
            CommandIcon(symbol: item.page.symbol, size: SettingsLayout.icon)
            VStack(alignment: .leading) {
                Text(item.setting ?? item.page.rawValue)
                if item.setting != nil { Text(item.page.rawValue).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .padding(.vertical, SettingsLayout.sidebarRow)
    }

    private func detail(_ page: SettingsPage) -> some View {
        ScrollViewReader { proxy in
            Form {
                SettingsHeader(page: page) { collapsed in
                    collapsedPage = collapsed ? page : nil
                }
                Group {
                    if !issues.isEmpty { Section { problems } }
                    switch page {
                    case .general:
                        GeneralSection()
                        PrivacySection()
                    case .appearance: AppearanceSection()
                    default: content(page, match?.page == page ? highlighted : nil)
                    }
                }.padding(.vertical, SettingsLayout.row)
            }
            .formStyle(.grouped).id(page)
            .onAppear { scroll(proxy) }
            .onChange(of: navigation.target) { scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let id = navigation.target else { return }
        navigation.target = nil
        // The page may still be bringing the row back.
        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
    }

    private var problems: some View {
        ForEach(issues, id: \.self) { Text($0).font(.callout).foregroundStyle(.red) }
    }
}

private struct SettingsHeader: View {
    let page: SettingsPage
    let onCollapse: (Bool) -> Void

    var body: some View {
        Section {
        } header: {
            VStack(spacing: 8) {
                CommandIcon(symbol: page.symbol, size: 60).padding(.bottom, 6)
                Text(page.rawValue).font(.title.bold()).foregroundStyle(.primary)
                    .onGeometryChange(for: Bool.self) {
                        $0.frame(in: .named("settingsDetail")).maxY <= 0
                    } action: { onCollapse($0) }
                Text(page.summary).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(SettingsLayout.header)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        }
    }
}
