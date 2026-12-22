import SwiftUI

struct BrowserRuleEditor<Apps: View>: View {
    private struct Row: Identifiable {
        let id = UUID()
        var condition: URLCondition
    }

    @State private var rule: BrowserRule
    @State private var rows: [Row]
    @State private var error: String?
    private let options: [BrowserOption]
    private let apps: ([String], @escaping ([String]) -> Void, @escaping (String) -> Void) -> Apps
    private let cancel: () -> Void
    private let save: (BrowserRule) throws -> Void

    init(
        rule: BrowserRule, options: [BrowserOption],
        apps: @escaping ([String], @escaping ([String]) -> Void, @escaping (String) -> Void) -> Apps,
        cancel: @escaping () -> Void, save: @escaping (BrowserRule) throws -> Void
    ) {
        _rule = State(initialValue: rule)
        _rows = State(initialValue: rule.conditions.map { Row(condition: $0) })
        self.options = options
        self.apps = apps
        self.cancel = cancel
        self.save = save
    }

    private var edited: BrowserRule {
        var result = rule
        result.conditions = rows.map(\.condition)
        return result
    }

    var body: some View {
        Section {
            TextField("Name", text: $rule.name)
            DestinationPicker(title: "Open In", options: options, selection: $rule.destination)
        }
        Section("URL Matches") {
            ForEach($rows) { $row in
                HStack {
                    Picker("Condition", selection: $row.condition.kind) {
                        ForEach(URLCondition.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                    TextField("URL", text: $row.condition.pattern, prompt: Text(row.condition.kind.example))
                        .labelsHidden()
                    Button { rows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove Condition")
                }
            }
            Button("Add Condition") { rows.append(Row(condition: URLCondition(kind: .domain, pattern: ""))) }
        }
        apps(rule.sources, { rule.sources = $0; error = nil }, { error = $0 })
        Section {
            Text(
                "Leave the apps empty to match links from any app. With both, a link must match a condition and come from one of the apps."
            ).font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    do { try save(edited) } catch { self.error = error.localizedDescription }
                }.disabled(!edited.isValid)
            }
        }
    }
}

private extension URLCondition.Kind {
    var title: String {
        switch self {
        case .domain: "Domain"
        case .prefix: "URL Prefix"
        case .contains: "URL Contains"
        }
    }

    var example: String {
        switch self {
        case .domain: "example.com"
        case .prefix: "example.com/team"
        case .contains: "team"
        }
    }
}
