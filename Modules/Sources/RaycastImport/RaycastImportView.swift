import Carbon
import CommandAPI
import SwiftUI

/// A group of settings the user can choose to import.
public enum RaycastSection: String, CaseIterable, Identifiable, Sendable {
    case snippets = "Snippets"
    case quicklinks = "Quicklinks"
    case shortcuts = "Shortcuts"
    case expansion = "Expand Keywords Automatically"
    case english = "Start in English"
    case exclusions = "Excluded Apps"

    public var id: Self { self }
}

public struct RaycastOutcome: Identifiable {
    public let section: RaycastSection
    let message: String
    let failed: Bool
    let details: [String]
    public var id: RaycastSection { section }

    public init(_ section: RaycastSection, _ message: String, failed: Bool = false, details: [String] = []) {
        self.section = section
        self.message = message
        self.failed = failed
        self.details = details
    }
}

/// Walks through opening an export, choosing what to import, and the result.
@MainActor public final class RaycastImporter: ObservableObject {
    public typealias Apply = (RaycastExport, Set<RaycastSection>) async -> [RaycastOutcome]

    enum Step {
        case password(RayconfigFile)
        case working
        case choose(RaycastExport)
        case done([RaycastOutcome])
        case failed(String)
    }

    @Published private(set) var step: Step?
    @Published private(set) var error: String?
    private let apply: Apply
    private var task: Task<Void, Never>?

    public init(apply: @escaping Apply) { self.apply = apply }

    /// Starts an import, unless the data isn’t a Raycast export.
    public func open(_ data: Data) throws {
        let file = try RayconfigFile(data)
        error = nil
        if file.encrypted { step = .password(file) } else { unlock(file, password: "") }
    }

    func unlock(_ file: RayconfigFile, password: String) {
        step = .working
        error = nil
        task = Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try file.open(password: password) } }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let export): step = .choose(export)
            case .failure(let failure):
                if file.encrypted {
                    error = failure.localizedDescription
                    step = .password(file)
                } else {
                    step = .failed(failure.localizedDescription)
                }
            }
        }
    }

    func start(_ export: RaycastExport, _ sections: Set<RaycastSection>) {
        step = .working
        // Not cancelled by closing the sheet, so a started import always finishes.
        Task {
            let outcomes = await apply(export, sections)
            if step != nil { step = .done(outcomes) }
        }
    }

    func close() {
        task?.cancel()
        step = nil
        error = nil
    }

    static func available(_ export: RaycastExport) -> [(section: RaycastSection, count: Int?)] {
        RaycastSection.allCases.compactMap { section in
            switch section {
            case .snippets: export.snippets.isEmpty ? nil : (section, export.snippets.count)
            case .quicklinks: export.quicklinks.isEmpty ? nil : (section, export.quicklinks.count)
            case .shortcuts: export.shortcuts.isEmpty ? nil : (section, export.shortcuts.count)
            case .expansion: export.expandsSnippets ? (section, nil) : nil
            case .english: export.inputSource.map(isEnglish) == true ? (section, nil) : nil
            case .exclusions:
                export.exclusionCount == 0 ? nil : (section, export.exclusionCount)
            }
        }
    }

    private static func isEnglish(_ source: String) -> Bool {
        let filter = [kTISPropertyInputSourceID as String: source] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
            let value = list.first.flatMap({ TISGetInputSourceProperty($0, kTISPropertyInputSourceIsASCIICapable) })
        else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue())
    }
}

extension RaycastExport {
    var exclusionCount: Int { Set(historyExclusions + snippetExclusions).count }
}

public extension View {
    func raycastImport(_ importer: RaycastImporter) -> some View { modifier(RaycastImportSheet(importer: importer)) }
}

private struct RaycastImportSheet: ViewModifier {
    @ObservedObject var importer: RaycastImporter

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { importer.step != nil }, set: { if !$0 { importer.close() } })) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Import from Raycast").font(.headline)
                switch importer.step {
                case .password(let file): PasswordStep(importer: importer, file: file)
                case .choose(let export): ChooseStep(importer: importer, export: export)
                case .done(let outcomes): ResultStep(importer: importer, outcomes: outcomes)
                case .failed(let message):
                    Text(message).font(.callout).foregroundStyle(.red)
                    DoneButton(importer: importer)
                case .working, nil: ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
                }
            }
            .padding(20).frame(width: 380)
        }
    }
}

private struct PasswordStep: View {
    @ObservedObject var importer: RaycastImporter
    let file: RayconfigFile
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        Text("Enter the password you chose when exporting. It isn’t saved.")
            .font(.callout).foregroundStyle(.secondary)
        SecureField("Password", text: $password).labelsHidden().focused($focused)
            // The field can take the focus only after it is in the window.
            .onAppear { DispatchQueue.main.async { focused = true } }
        if let error = importer.error { Text(error).font(.callout).foregroundStyle(.red) }
        Buttons(importer: importer, action: "Open", disabled: password.isEmpty) {
            importer.unlock(file, password: password)
        }
    }
}

private struct ChooseStep: View {
    let importer: RaycastImporter
    let export: RaycastExport
    @State private var excluded = Set<RaycastSection>()

    var body: some View {
        let items = RaycastImporter.available(export)
        if items.isEmpty {
            Text("This export has no settings that Capeshift can use.").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items, id: \.section) { item in
                    HStack {
                        Toggle(
                            item.section.rawValue,
                            isOn: Binding(
                                get: { !excluded.contains(item.section) },
                                set: { if $0 { excluded.remove(item.section) } else { excluded.insert(item.section) } }))
                        Spacer()
                        if let count = item.count { Text("\(count)").monospacedDigit().foregroundStyle(.secondary) }
                    }
                }
            }
            Text("Your current settings are kept. Shortcuts already in use are skipped.")
                .font(.callout).foregroundStyle(.secondary)
        }
        let chosen = Set(items.map(\.section)).subtracting(excluded)
        Buttons(importer: importer, action: "Import", disabled: chosen.isEmpty) { importer.start(export, chosen) }
    }
}

private struct ResultStep: View {
    let importer: RaycastImporter
    let outcomes: [RaycastOutcome]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(outcomes) { outcome in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(outcome.section.rawValue).fontWeight(.medium)
                        Text(outcome.message).foregroundStyle(outcome.failed ? .red : .secondary)
                        ForEach(Array(outcome.details.enumerated()), id: \.offset) {
                            Text($0.element).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
        DoneButton(importer: importer)
    }
}

private struct DoneButton: View {
    let importer: RaycastImporter

    var body: some View {
        HStack {
            Spacer()
            Button("Done") { importer.close() }.keyboardShortcut(.defaultAction)
        }
    }
}

private struct Buttons: View {
    let importer: RaycastImporter
    let action: String
    let disabled: Bool
    let run: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button("Cancel") { importer.close() }.keyboardShortcut(.cancelAction)
            Button(action, action: run).keyboardShortcut(.defaultAction).disabled(disabled)
        }
    }
}
