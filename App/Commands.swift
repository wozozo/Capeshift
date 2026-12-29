import Assistant
import Calculator
import CommandAPI

/// The commands that belong to the app instead of a module, and the ones that combine others.
enum Commands {
    static let openPalette = Descriptor("palette.open", "Open Command Palette", "magnifyingglass", visible: false)
    static let settings = Descriptor(
        "settings.open", "Capeshift Settings", "slider.horizontal.3",
        aliases: ["preferences", "settings", "shortcuts", "keys"], allowsShortcut: false)
    static let history = Descriptor(
        "clipboard.history", "Clipboard History", "list.clipboard", aliases: ["clipboard", "history", "paste"])
    static let cleanKeyboard = Descriptor(
        "keyboard.clean", "Clean Keyboard…", "keyboard",
        aliases: ["lock keyboard", "clean", "キーボード掃除", "キーボードロック", "清掃"], group: "System")
    static let processes = Descriptor(
        "system.killProcess", "Process Manager", "waveform.path.ecg",
        aliases: [
            "kill", "kill process", "activity monitor", "force quit", "cpu", "memory", "プロセス", "強制終了",
            "port", "open ports", "kill process by port", "port manager", "lsof", "ポート",
        ], group: "System")
    static let inspectPort = Descriptor(
        "system.inspectTCPPort", "Inspect TCP Port", "network", input: .text, visible: false)
    static let snippets = Descriptor(
        "snippets.search", "Search Snippets", "text.quote", aliases: ["snippet", "snippets", "template"])
    static let chat = Descriptor(
        "chat.open", "AI Chat", "bubble.left.and.bubble.right", aliases: ["chat", "ask", "ai"])
    static let translate = Descriptor(
        AssistantCommand.translate.rawValue, AssistantCommand.translate.title, "character.bubble",
        aliases: ["translate", "translation"])
    static let summarize = Descriptor(
        AssistantCommand.summarize.rawValue, AssistantCommand.summarize.title, "text.line.3.summary",
        aliases: ["summarize", "summary"])
    static let summarizePage = Descriptor(
        AssistantCommand.summarizePage.rawValue, AssistantCommand.summarizePage.title, "doc.text.magnifyingglass",
        aliases: ["summarize", "summary", "web", "browser"])
    static let summarizeVideo = Descriptor(
        AssistantCommand.summarizeVideo.rawValue, AssistantCommand.summarizeVideo.title, "play.rectangle",
        aliases: ["summarize", "summary", "transcript", "captions"])
    static let copyAnswer = Descriptor(
        "answer.copy", "Copy Answer", "doc.on.doc", input: .text, visible: false, completion: "Copied")
    static let workflows: [(Descriptor, [String])] = [
        (
            Descriptor(
                "screen.preview", "Capture Area", "viewfinder",
                aliases: ["ss", "screenshot", "capture", "scroll"], needsScreen: true),
            ["capture.choose"]
        ),
        (
            Descriptor(
                "screen.text", "Copy Text from Screen", "text.viewfinder",
                aliases: ["ocr", "text", "recognize text", "scan"], needsScreen: true, completion: "Text copied"),
            ["capture.region", "vision.readText", "clipboard.writeText"]
        ),
        (
            Descriptor(
                "screen.copy", "Copy Area to Clipboard", "rectangle.on.rectangle",
                aliases: ["copy", "screenshot", "capture"], needsScreen: true, completion: "Image copied"),
            ["capture.region", "clipboard.writeImage"]
        ),
        (
            Descriptor(
                "image.edit", "Edit Image", "pencil",
                aliases: ["annotate", "draw", "mosaic", "markup"], input: .image),
            ["image.annotate", "overlay.show"]
        ),
        (
            Descriptor(
                "image.text", "Copy Text from Image", "text.viewfinder",
                aliases: ["ocr", "text", "recognize text"], input: .image, completion: "Text copied"),
            ["vision.readText", "clipboard.writeText"]
        ),
        (Calculator.copy, ["clipboard.writeText"]),
        (copyAnswer, ["clipboard.writeText"]),
    ]

    /// The menu bar’s commands, with a divider between the groups.
    static func menu(_ catalog: [Descriptor]) -> [[Descriptor]] {
        [
            [Descriptor(openPalette.id, "Open Capeshift", openPalette.symbol)],
            catalog.filter { command in workflows.contains { $0.0.id == command.id } },
            [history, snippets, chat],
            catalog.filter { $0.group != nil },
            [Descriptor(settings.id, "Settings…", "gearshape")],
        ]
    }
}

extension Action {
    /// A command without input or output that `owner` runs.
    init<Owner: AnyObject & Sendable>(
        _ info: Descriptor, by owner: Owner, run: @escaping @MainActor (Owner, Invocation) async throws -> Void
    ) {
        self.init(info) { [weak owner] _, context in
            if let owner { try await run(owner, context) }
            return .none
        }
    }
}
