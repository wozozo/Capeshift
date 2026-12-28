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
    @ViewBuilder let content: (SettingsPage) -> Content
    @State private var query = ""
    @State private var match: SettingsMatch?

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            sidebar
                .searchable(text: $query, placement: .sidebar, prompt: "Search settings")
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(220)
        } detail: {
            detail(navigation.page)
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
        let title = ToolbarItem(placement: .navigation) {
            Text(navigation.page.rawValue).font(.title3.weight(.semibold)).fixedSize().accessibilityAddTraits(.isHeader)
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

    // One list for both states, because replacing it takes the focus from the search field.
    private var sidebar: some View {
        let searching = !query.allSatisfy(\.isWhitespace)
        let matches = SettingsPage.matches(query)
        return List(
            selection: Binding(
                get: { searching ? match : SettingsMatch(page: navigation.page, setting: nil) },
                set: {
                    guard let next = $0 else { return }
                    match = next
                    navigation.open(next.page)
                })
        ) {
            if searching {
                ForEach(matches) { row($0) }
            } else {
                Section { pages(SettingsPage.main) }
                Section { pages(SettingsPage.features) }
            }
        }
        .overlay { if searching && matches.isEmpty { ContentUnavailableView.search(text: query) } }
        .onChange(of: query) { match = nil }
    }

    private func pages(_ pages: [SettingsPage]) -> some View {
        ForEach(pages.map { SettingsMatch(page: $0, setting: nil) }) { row($0) }
    }

    private func row(_ item: SettingsMatch) -> some View {
        HStack(spacing: SettingsLayout.iconGap) {
            SettingsIcon(page: item.page, size: SettingsLayout.icon)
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
                if let summary = page.summary { SettingsHeader(page: page, summary: summary) }
                Group {
                    if !issues.isEmpty { Section { problems } }
                    switch page {
                    case .general:
                        GeneralSection()
                        PrivacySection()
                    case .appearance: AppearanceSection()
                    default: content(page)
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
    let summary: String

    var body: some View {
        Section {
        } header: {
            VStack(spacing: 8) {
                SettingsIcon(page: page, size: 60).padding(.bottom, 6)
                Text(page.rawValue).font(.title.bold()).foregroundStyle(.primary)
                Text(summary).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(SettingsLayout.header).accessibilityElement(children: .combine)
        }
    }
}
