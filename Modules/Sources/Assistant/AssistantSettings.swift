import SwiftUI

public struct AssistantSettings: View {
    private enum Check: Equatable { case running, passed }

    /// What decides whether searches work.
    private struct SearchCheck: Equatable { let on: Bool, saved: Bool }

    private static let retention = URL(string: "https://opencode.ai/docs/go/#privacy")

    @ObservedObject private var assistant: Assistant
    @ObservedObject private var commands: AICommandLibrary
    @State private var key = ""
    @State private var saved = false
    @State private var keyInFile = false
    @State private var check: Check?
    @State private var error: String?
    @State private var modelError: String?
    @State private var searchProblem: ChatSearch.Problem?
    @State private var searchError: String?

    public init(_ assistant: Assistant, commands: AICommandLibrary) {
        self.assistant = assistant
        self.commands = commands
    }

    public var body: some View {
        Section {
            Toggle(isOn: Binding(get: { assistant.preferences.enabled }, set: enable)) {
                Text("AI Commands for Selected Text")
                Text(
                    "When you run a command, Capeshift sends the text you selected to the model you choose, through OpenCode Go."
                )
            }
            // On one row, because a modifier on the section would run for each row.
            .task { await assistant.refreshModels() }
            // The result was for the previous model.
            .onChange(of: checkedModel) {
                check = nil
                error = nil
            }
            LabeledContent("API Key") {
                if keyInFile {
                    Text("From ~/.config/capeshift/env").foregroundStyle(.secondary)
                } else if saved {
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
            search
        }
        .onAppear { perform {} }
        if let draft = commands.draft {
            // Another command starts without the previous one's error.
            AICommandEditor(
                library: commands, standard: assistant.preferences.defaultModel, models: assistant.catalog
            ).id(draft.id)
        } else {
            models
        }
    }

    private var search: some View {
        Toggle(isOn: Binding(get: { assistant.preferences.searches }, set: allowSearches)) {
            Text("Web Search in Chats")
            Text(
                "Models can search the web while they answer. Each search costs $0.01, up to 5 for each message, and is paid from your OpenCode balance, not your Go plan. The model writes the search terms, which may include parts of the chat, and they are sent to OpenCode without asking."
            )
            if let searchError { Text(searchError).foregroundStyle(.red) }
            if let searchProblem { SearchProblemText(message: searchProblem.message).foregroundStyle(.red) }
        }
        .task(id: SearchCheck(on: assistant.preferences.searches, saved: saved)) {
            searchProblem = nil
            guard assistant.preferences.searches, saved else { return }
            let problem = await assistant.searchProblem()
            // The switch or the key changed meanwhile.
            guard !Task.isCancelled else { return }
            searchProblem = problem
        }
    }

    private var models: some View {
        Section("AI Commands") {
            ModelPicker(
                "Default Model",
                choice: Binding(
                    get: { assistant.preferences.defaultModel },
                    set: { choice in if let choice { change { $0.defaultModel = choice } } }),
                standard: nil, models: assistant.catalog)
            ForEach(AssistantCommand.allCases, id: \.self) { command in
                ModelPicker(
                    command.title,
                    choice: Binding(
                        get: { assistant.preferences.models[command.rawValue] },
                        set: { choice in change { $0.models[command.rawValue] = choice } }),
                    standard: assistant.preferences.defaultModel, models: assistant.catalog)
            }
            if let modelError { Text(modelError).foregroundStyle(.red) }
            AICommandRows(library: commands, standard: assistant.preferences.defaultModel)
            LabeledContent {
                if assistant.catalogIssue != nil {
                    Button("Try Again") { Task { await assistant.refreshModels() } }
                }
            } label: {
                if let issue = assistant.catalogIssue { Text(issue).foregroundStyle(.red) }
                if let page = Self.retention { Link("Data Retention by Model", destination: page) }
            }
        }
    }

    private func change(_ change: (inout AssistantPreferences) -> Void) {
        var preferences = assistant.preferences
        change(&preferences)
        do {
            try assistant.update(preferences)
            modelError = nil
        } catch { modelError = error.localizedDescription }
    }

    private func enable(_ on: Bool) {
        var preferences = assistant.preferences
        preferences.enabled = on
        perform { try assistant.update(preferences) }
    }

    private func allowSearches(_ on: Bool) {
        var preferences = assistant.preferences
        preferences.searches = on
        do {
            try assistant.update(preferences)
            searchError = nil
        } catch { searchError = error.localizedDescription }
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
        keyInFile = assistant.keyInFile
        do {
            try change()
            saved = try assistant.hasKey()
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    /// The model that the connection is checked with.
    private var checkedModel: ModelChoice { assistant.preferences.model(for: .translate) }

    private func checkConnection() {
        let model = checkedModel
        check = .running
        error = nil
        Task {
            do {
                _ = try await assistant.translate("Good morning.")
                guard model == checkedModel else { return }
                check = .passed
            } catch {
                guard model == checkedModel else { return }
                check = nil
                self.error = error.localizedDescription
            }
        }
    }
}
