import SwiftUI

/// Passes recorded keys on, and tells exactly once, with `.cancel`, that the recording ended.
@MainActor final class KeyRecording {
    private var done: ((Recorded) -> Void)?
    var active: Bool { done != nil }

    func begin(_ done: @escaping (Recorded) -> Void) { self.done = done }

    func receive(_ key: Recorded) {
        if key == .cancel { end() } else { done?(key) }
    }

    func end() {
        let done = done
        self.done = nil
        done?(.cancel)
    }
}

extension View {
    /// Calls `stop` when the window closes or something else takes the keyboard.
    func onFocusLoss(_ stop: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in stop() }
    }

    /// Calls `stop` as well when the view disappears, so that no recording outlives it.
    func endsRecording(_ stop: @escaping () -> Void) -> some View { onDisappear(perform: stop).onFocusLoss(stop) }
}
