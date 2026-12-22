import SwiftUI

public struct AssistantSettings: View {
    private enum Check: Equatable { case running, passed }

    @ObservedObject private var assistant: Assistant
    @State private var key = ""
    @State private var saved = false
    @State private var check: Check?
    @State private var error: String?

    public init(_ assistant: Assistant) { self.assistant = assistant }

    public var body: some View {
        Section {
            Toggle(isOn: Binding(get: { assistant.preferences.enabled }, set: enable)) {
                Text("Translate and Summarize Selected Text")
                Text(
                    "When you run Translate Selection or Summarize Selection, Capeshift sends the text you selected to Muse Ember 1.1 through OpenCode Go. The provider keeps it for 30 days."
                )
            }
            LabeledContent("API Key") {
                if saved {
                    Text("Saved in Keychain").foregroundStyle(.secondary)
                    Button("Remove") { perform { try assistant.removeKey() } }
                } else {
                    SecureField("API Key", text: $key, prompt: Text("OpenCode Go")).labelsHidden().onSubmit(saveKey)
                    Button("Save", action: saveKey)
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            LabeledContent {
                Button("Check Connection", action: checkConnection).disabled(!saved || check == .running)
            } label: {
                if let error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(check == .running ? "Checking…" : check == .passed ? "Connected" : "Connection")
                }
            }
        }
        .onAppear { perform {} }
    }

    private func enable(_ on: Bool) {
        var preferences = assistant.preferences
        preferences.enabled = on
        perform { try assistant.update(preferences) }
    }

    private func saveKey() {
        perform {
            try assistant.setKey(key)
            key = ""
        }
    }

    /// Makes the change, then shows whether a key is saved.
    private func perform(_ change: () throws -> Void) {
        check = nil
        do {
            try change()
            saved = try assistant.hasKey()
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func checkConnection() {
        check = .running
        error = nil
        Task {
            do {
                _ = try await assistant.translate("Good morning.")
                check = .passed
            } catch {
                check = nil
                self.error = error.localizedDescription
            }
        }
    }
}
