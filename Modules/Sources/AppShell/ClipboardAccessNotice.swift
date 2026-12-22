import AppKit
import Combine
import SwiftUI

/// A row explaining that macOS blocks reading the clipboard. Checks again whenever a window becomes key.
public struct ClipboardAccessNotice: View {
    private let message: String
    @StateObject private var access: ClipboardAccess

    public init(_ message: String, blocked: @escaping () -> Bool) {
        self.message = message
        _access = StateObject(wrappedValue: ClipboardAccess(blocked))
    }

    public var body: some View {
        if access.isBlocked {
            LabeledContent {
                Button("Open System Settings") {
                    if let url = URL(
                        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")
                    {
                        NSWorkspace.shared.open(url)
                    }
                }
            } label: {
                Text(message).foregroundStyle(.red)
            }
        }
    }
}

/// Keeps checking while the row is hidden, when no view is left to receive the notification.
@MainActor private final class ClipboardAccess: ObservableObject {
    @Published private(set) var isBlocked: Bool
    private var check: AnyCancellable?

    init(_ blocked: @escaping () -> Bool) {
        isBlocked = blocked()
        check = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .sink { [weak self] _ in self?.isBlocked = blocked() }
    }
}
