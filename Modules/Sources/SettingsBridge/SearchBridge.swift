import CommandAPI
import Launcher
import Preferences

private extension SearchPreferences.Mode {
    /// The raw value is a label, which can change.
    var syncID: String {
        switch self {
        case .always: "always"
        case .fallback: "fallback"
        case .keyword: "keyword"
        case .off: "off"
        }
    }
}

extension SearchPreferences {
    var shared: SyncProfile.Search {
        .init(
            mode: mode.syncID, engine: engine.rawValue.lowercased(),
            keywords: Dictionary(uniqueKeysWithValues: keywords.map { ($0.key.lowercased(), $0.value) }),
            startInEnglish: startInEnglish)
    }

    init(_ shared: SyncProfile.Search) throws {
        self.init()
        guard let mode = Mode.allCases.first(where: { $0.syncID == shared.mode }),
            let engine = WebSearch.allCases.first(where: { $0.rawValue.lowercased() == shared.engine }),
            shared.keywords.count == WebSearch.allCases.count
        else { throw Failure.message("Unsupported search settings.") }
        self.mode = mode
        self.engine = engine
        startInEnglish = shared.startInEnglish
        for item in WebSearch.allCases { keywords[item.rawValue] = shared.keywords[item.rawValue.lowercased()] }
        try validate()
    }
}
