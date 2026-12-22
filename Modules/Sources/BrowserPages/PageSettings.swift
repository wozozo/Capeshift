import SwiftUI

public struct PageSettings: View {
    /// The ID of the switch, to scroll to.
    public static let row = "pages.enabled"
    private static let store = URL(string: "https://www.raycast.com/browser-extension")

    @ObservedObject private var pages: BrowserPages
    @State private var error: String?

    public init(_ pages: BrowserPages) { self.pages = pages }

    public var body: some View {
        Section("Web Pages") {
            Toggle(isOn: Binding(get: { pages.preferences.enabled }, set: enable)) {
                Text("Read Pages with Raycast Companion")
                Text(
                    "When you run Summarize Page, Capeshift reads the active tab in Chrome or Safari, even if you are signed in there, and sends its text to Muse Ember 1.1 through OpenCode Go. The provider keeps it for 30 days."
                )
            }
            .id(Self.row)
            if pages.status != .off {
                LabeledContent {
                    if case .failed = pages.status {
                        Button("Try Again", action: pages.retry)
                    } else if pages.status == .waiting, let store = Self.store {
                        Link("Get Extension", destination: store)
                    }
                } label: {
                    switch pages.status {
                    case .failed(let message): Text(message).foregroundStyle(.red)
                    case .connected: Text("Connected")
                    default: Text("Waiting for Raycast Companion…")
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
    }

    private func enable(_ on: Bool) {
        var preferences = pages.preferences
        preferences.enabled = on
        do {
            try pages.update(preferences)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
