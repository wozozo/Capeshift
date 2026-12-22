import CommandAPI
import SwiftUI

public struct SearchPreferences: Codable, Equatable {
    public enum Mode: String, Codable, CaseIterable {
        case always = "Always"
        case fallback = "When No Local Matches Are Found"
        case keyword = "By Keyword Only"
        case off = "Off"
    }

    private var englishOnOpen: Bool?
    public var startInEnglish: Bool {
        get { englishOnOpen ?? false }
        set { englishOnOpen = newValue ? true : nil }
    }

    public var mode = Mode.always
    public var engine = WebSearch.google
    public var keywords = ["Google": "g", "YouTube": "yt", "DuckDuckGo": "ddg"]

    public var webEnabled: Bool { mode != .off }

    /// The lowercase words that start a Web search.
    public var reservedWords: Set<String> { Set(keywords.values).union(WebSearch.allCases.map { $0.rawValue.lowercased() }) }

    public init() {}

    public func validate() throws {
        let names = WebSearch.allCases.map(\.rawValue)
        guard Set(keywords.keys) == Set(names), Set(keywords.values).count == names.count,
            keywords.allSatisfy({ name, key in
                !key.isEmpty && key.lowercased() == key && !key.contains(where: { $0.isWhitespace })
                    && !names.contains(where: { $0 != name && $0.lowercased() == key })
            }) else { throw Failure.message("Invalid search keywords.") }
    }

    func engine(for keyword: String) -> WebSearch? {
        WebSearch.allCases.first {
            $0.rawValue.lowercased() == keyword || keywords[$0.rawValue] == keyword
        }
    }

    func explicitSearch(_ query: String) -> Candidate? {
        let words = query.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        guard words.count == 2, let engine = engine(for: words[0].lowercased()) else { return nil }
        return engine.candidate(String(words[1]).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

public struct SearchSettings: View {
    @State private var preferences: SearchPreferences
    @State private var error: String?
    private let editing: (Bool) -> Void
    private let save: (SearchPreferences) throws -> Void

    public init(_ preferences: SearchPreferences, editing: @escaping (Bool) -> Void = { _ in }, save: @escaping (SearchPreferences) throws -> Void) {
        _preferences = State(initialValue: preferences)
        self.editing = editing
        self.save = save
    }

    private func update(_ value: SearchPreferences) {
        do {
            try save(value)
            preferences = value
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    public var body: some View {
        let settings = Binding(get: { preferences }, set: update)
        Section {
            Picker("Input Mode on Open", selection: settings.startInEnglish) {
                Text("Keep Current").tag(false)
                Text("English").tag(true)
            }
            Picker("Web Search", selection: settings.mode) {
                ForEach(SearchPreferences.Mode.allCases, id: \.self) { mode in
                    Text(mode == .fallback ? "No Local Matches" : mode.rawValue)
                }
            }
            Picker("Default Engine", selection: settings.engine) {
                ForEach(WebSearch.allCases, id: \.self) { engine in
                    Text(engine.rawValue)
                }
            }.disabled(preferences.mode == .off || preferences.mode == .keyword)
            Text("Searches open in your default browser. Nothing is sent while you type.")
                .font(.callout).foregroundStyle(.secondary)
        }

        Section("Search Keywords") {
            ForEach(WebSearch.allCases, id: \.self) { engine in
                SearchKeyword(engine: engine, settings: settings, onEditing: editing)
            }
            let example = preferences.keywords[preferences.engine.rawValue] ?? preferences.engine.rawValue
            Text("Type a keyword or engine name followed by a space and your search. Try “\(example) weather”.")
                .font(.callout).foregroundStyle(.secondary)
        }.disabled(preferences.mode == .off)

        Section {
            if let error { Text(error).foregroundStyle(.red) }
            Button("Restore Defaults") { update(SearchPreferences()) }.disabled(preferences == SearchPreferences())
        }
    }
}

private struct SearchKeyword: View {
    let engine: WebSearch
    @Binding var settings: SearchPreferences
    let onEditing: (Bool) -> Void
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        let keyword = settings.keywords[engine.rawValue] ?? ""
        LabeledContent(engine.rawValue) {
            Button {
                draft = keyword
                editing = true
            } label: {
                HStack {
                    Text(keyword).font(.system(size: 12)).lineLimit(1)
                        .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 20)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.22)))
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain).help("Edit Keyword")
            .onChange(of: editing) { _, value in onEditing(value) }
            .onDisappear { if editing { onEditing(false) } }
            .popover(isPresented: $editing) {
                let key = draft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let owner = settings.engine(for: key)
                let invalid = key.isEmpty || key.contains(where: { $0.isWhitespace })
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(engine.rawValue) Keyword").font(.headline)
                    TextField("Keyword", text: $draft)
                    if invalid {
                        Text("Enter one word.").foregroundStyle(.secondary)
                    } else if let owner, owner != engine {
                        Text("Already used by \(owner.rawValue).").foregroundStyle(.red)
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                        Button("Save") {
                            settings.keywords[engine.rawValue] = key
                            editing = false
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(invalid || (owner != nil && owner != engine))
                    }
                }.padding(16).frame(width: 240)
            }
        }
    }
}
