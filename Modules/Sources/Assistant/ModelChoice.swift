/// A model of OpenCode Go and how much it thinks before it answers.
public struct ModelChoice: Codable, Equatable, Sendable {
    var id: String
    /// Kept to show the choice while the list of models can’t be read.
    var name: String
    /// Nil leaves the effort to the model. A string, because models have different levels and may get new ones.
    var effort: String?

    static let standard = ModelChoice(id: "muse-ember-1.1", name: "Muse Ember 1.1", effort: "minimal")
}

/// The commands that come with Capeshift. The raw values are the IDs of the commands.
public enum AssistantCommand: String, CaseIterable, Sendable {
    case translate = "text.translate"
    case summarize = "text.summarize"
    case summarizePage = "page.summarize"
    case summarizeVideo = "video.summarize"

    public var title: String {
        switch self {
        case .translate: "Translate Selection"
        case .summarize: "Summarize Selection"
        case .summarizePage: "Summarize Page"
        case .summarizeVideo: "Summarize YouTube Video"
        }
    }

    /// What the user would ask for in a chat to get the same answer.
    var request: String {
        switch self {
        case .translate: "Translate this text."
        case .summarize: "Summarize this text."
        case .summarizePage: "Summarize this web page."
        case .summarizeVideo: "Summarize this YouTube video from its transcript."
        }
    }
}
