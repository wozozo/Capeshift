/// Older installs cached complete routes. Only a local display name is needed while offline.
public struct AudioLabels: Codable {
    var titles: [String: String]

    public init(titles: [String: String] = [:]) { self.titles = titles }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let names = try? value.decode([String: String].self) { titles = names }
        else {
            titles = [:]
            for route in try value.decode([AudioRoute].self) { titles[route.id] = route.name + " · " + route.direction.label }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(titles)
    }
}

/// The names of the devices and profiles that shortcuts use, to show them while they are disconnected.
struct AudioLabelStore {
    /// The items with a keyboard shortcut and the ones on a mouse button. Others are ignored.
    var keyboard: Set<String>
    var mouse: Set<String>
    private(set) var titles: [String: String]
    /// Whether the titles changed after they were last saved.
    private(set) var unsaved = false

    init(_ labels: AudioLabels, keyboard: Set<String>, mouse: Set<String>) {
        self.keyboard = keyboard
        self.mouse = mouse
        titles = labels.titles
        _ = update([:])
        // Dropping old names isn’t worth writing the file at every start.
        unsaved = false
    }

    static func covers(_ id: String) -> Bool {
        id.hasPrefix("audio.output.") || id.hasPrefix("audio.input.") || id.hasPrefix("audio.profile.")
    }

    /// Takes the names of the connected items. Returns whether an item is no longer used.
    mutating func update(_ connected: [String: String]) -> Bool {
        var next = [String: String]()
        for id in keyboard.union(mouse) where Self.covers(id) {
            next[id] = connected[id] ?? titles[id] ?? (id.hasPrefix("audio.profile.") ? "Linked Devices" : "Audio Device")
        }
        guard next != titles else { return false }
        defer { titles = next }
        unsaved = true
        return titles.keys.contains { next[$0] == nil }
    }

    /// Saves changed titles. After a failure, the next call tries again.
    mutating func save(_ write: (AudioLabels) throws -> Void) throws {
        guard unsaved else { return }
        try write(AudioLabels(titles: titles))
        unsaved = false
    }
}
