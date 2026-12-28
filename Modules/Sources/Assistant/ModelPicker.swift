import SwiftUI

/// Chooses a model and its reasoning, and says what the provider does with the text.
struct ModelPicker: View {
    private let title: String
    private let options: ModelOptions

    /// `standard` offers to follow the default model, which a nil choice stands for. `models` is nil until they are read.
    init(_ title: String, choice: Binding<ModelChoice?>, standard: ModelChoice?, models: [ModelInfo]?) {
        self.title = title
        options = ModelOptions(choice: choice, standard: standard, models: models)
    }

    var body: some View {
        LabeledContent {
            HStack { options }.labelsHidden().fixedSize()
        } label: {
            Text(title)
            if let note = retentionNote((options.choice ?? options.standard).flatMap(options.info)) { Text(note) }
        }
    }
}

/// The two pickers for a model and its reasoning.
private struct ModelOptions: View {
    @Binding var choice: ModelChoice?
    let standard: ModelChoice?
    let models: [ModelInfo]?

    var body: some View {
        Picker("Model", selection: model) {
            if let standard {
                Text("Default (\(standard.summary))").tag(String?.none)
                Divider()
            }
            // A saved model stays selected, even if it is gone or the list can’t be read.
            if let choice, info(choice) == nil {
                Text(models == nil ? choice.name : choice.name + " (Unavailable)").tag(Optional(choice.id))
            }
            ForEach(models ?? []) { model in
                Text(model.trains == true ? model.name + " (Trains on Your Text)" : model.name)
                    .tag(Optional(model.id))
            }
        }
        if choice != nil { ReasoningPicker(choice: $choice, models: models) }
    }

    fileprivate func info(_ choice: ModelChoice) -> ModelInfo? { models?.first { $0.id == choice.id } }

    private var model: Binding<String?> {
        Binding(
            get: { choice?.id },
            set: { id in
                guard id != choice?.id else { return }
                let effort = (choice ?? standard)?.effort
                choice = models?.first { $0.id == id }?.choice(keeping: effort)
            })
    }
}

/// How much the chosen model thinks. Shows nothing without a choice.
struct ReasoningPicker: View {
    @Binding var choice: ModelChoice?
    let models: [ModelInfo]?

    var body: some View {
        if let choice {
            Picker("Reasoning", selection: effort) {
                Text(effortName(nil)).tag(String?.none)
                ForEach(efforts(of: choice), id: \.self) { Text(effortName($0)).tag(Optional($0)) }
            }
        }
    }

    private func efforts(of choice: ModelChoice) -> [String] {
        let known = models?.first { $0.id == choice.id }?.efforts ?? []
        guard let saved = choice.effort, !known.contains(saved) else { return known }
        return known + [saved]
    }

    private var effort: Binding<String?> {
        Binding(get: { choice?.effort }, set: { choice?.effort = $0 })
    }
}

extension ModelChoice {
    /// The model with its reasoning, for places that don’t show the reasoning on its own.
    var summary: String { "\(name), \(effortName(effort))" }
}

func effortName(_ effort: String?) -> String {
    switch effort {
    case nil: "Auto"
    case "xhigh": "Extra High"
    case let effort?: effort.capitalized
    }
}

/// What the provider does with the text, as far as known. OpenCode Go doesn’t say here for how long it is kept.
func retentionNote(_ model: ModelInfo?) -> String? {
    if model?.trains == true { return "The provider may keep your text and use it for training." }
    return switch model?.zdr {
    case true?: "The provider doesn’t keep your text."
    case false?: "The provider may keep your text for a limited time."
    case nil: nil
    }
}
