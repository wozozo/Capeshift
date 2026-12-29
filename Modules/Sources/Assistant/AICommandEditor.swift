import Controls
import SwiftUI

/// The user’s commands, as rows of the AI Commands section.
struct AICommandRows: View {
    @ObservedObject var library: AICommandLibrary
    let standard: ModelChoice
    @State private var error: String?

    var body: some View {
        let commands = library.preferences.commands.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        ForEach(commands) { command in
            EditableRow(name: command.name, edit: { library.draft = command }, delete: { delete(command) }) {
                Text(command.name).lineLimit(1)
                Spacer()
                Text((command.model ?? standard).summary).lineLimit(1).foregroundStyle(.secondary)
            }
        }
        if let error = error ?? library.issue { Text(error).foregroundStyle(.red) }
        Button("New AI Command") { library.draft = AICommand() }
    }

    private func delete(_ command: AICommand) {
        do {
            try library.remove(command.id)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

/// Edits `library.draft` in place, so the text stays until it is saved or cancelled.
struct AICommandEditor: View {
    @ObservedObject var library: AICommandLibrary
    let standard: ModelChoice
    let models: [ModelInfo]?
    @State private var error: String?
    @FocusState private var naming: Bool

    var body: some View {
        Section("AI Command") {
            TextField("Name", text: field(\.name, or: ""))
                .focused($naming)
                // The field can take the focus only after it is in the window.
                .onAppear { DispatchQueue.main.async { naming = true } }
            VStack(alignment: .leading, spacing: 6) {
                Text("Prompt").accessibilityHidden(true)
                TextEditor(text: field(\.prompt, or: "")).font(.system(size: 13)).frame(minHeight: 120)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.22)))
                    .accessibilityLabel("Prompt")
                Text("Say what to do with the text. The text itself is sent along with the prompt.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("Input", selection: field(\.input, or: .selection)) {
                Text("Selected Text").tag(AICommand.Input.selection)
                Text("Web Page").tag(AICommand.Input.page)
            }
            ModelPicker("Model", choice: field(\.model, or: nil), standard: standard, models: models)
            Picker("Output", selection: field(\.output, or: .show)) {
                Text("Show Answer").tag(AICommand.Output.show)
                Text("Replace Selection").tag(AICommand.Output.replace)
            }.disabled(library.draft?.input == .page)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { library.draft = nil }.keyboardShortcut(.cancelAction)
                // Return alone starts a new line in the prompt.
                Button("Save", action: save).keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func field<T>(_ path: WritableKeyPath<AICommand, T>, or empty: T) -> Binding<T> {
        Binding(get: { library.draft?[keyPath: path] ?? empty }, set: { library.draft?[keyPath: path] = $0 })
    }

    /// Keeps the fields when saving fails.
    private func save() {
        guard let draft = library.draft else { return }
        do {
            try library.put(draft)
            library.draft = nil
        } catch { self.error = error.localizedDescription }
    }
}
