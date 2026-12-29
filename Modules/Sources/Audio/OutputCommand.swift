import CommandAPI

/// Changes the default output. The IDs stay `system.…`, because saved and synced shortcuts use them.
enum OutputCommand: String, CaseIterable {
    case mute, volumeUp, volumeDown, volume0, volume25, volume50, volume75, volume100

    var info: Descriptor {
        switch self {
        case .mute: describe("Toggle Output Mute", "speaker.slash", ["toggle mute", "unmute", "sound"])
        case .volumeUp: describe("Volume Up", "speaker.plus", ["sound", "louder"])
        case .volumeDown: describe("Volume Down", "speaker.minus", ["sound", "quieter"])
        case .volume0: volume(0)
        case .volume25: volume(25)
        case .volume50: volume(50)
        case .volume75: volume(75)
        case .volume100: volume(100)
        }
    }

    private func describe(_ title: String, _ symbol: String, _ aliases: [String]) -> Descriptor {
        Descriptor("system." + rawValue, title, symbol, aliases: aliases, group: "Audio")
    }

    private func volume(_ percent: Int) -> Descriptor {
        describe("Set Volume to \(percent)%", "speaker.wave.2", ["volume \(percent)", "sound"])
    }

    /// Returns what to tell the user.
    func run() throws -> String {
        switch self {
        case .mute:
            let output = try AudioControl()
            let muted = try !output.muted()
            try output.setMuted(muted)
            return muted ? "Muted" : "Unmuted"
        case .volumeUp: return try step(1)
        case .volumeDown: return try step(-1)
        case .volume0: return try set(0)
        case .volume25: return try set(0.25)
        case .volume50: return try set(0.5)
        case .volume75: return try set(0.75)
        case .volume100: return try set(1)
        }
    }

    private func step(_ steps: Int) throws -> String {
        try set(steppedVolume(AudioControl().volume(), by: steps), unmute: steps > 0)
    }

    private func set(_ value: Float) throws -> String { try set(value, unmute: value > 0) }

    private func set(_ value: Float, unmute: Bool) throws -> String {
        let output = try AudioControl()
        try output.setVolume(value)
        // Some devices have a volume but no mute control.
        if unmute, (try? output.muted()) == true { try output.setMuted(false) }
        return "Volume \(Int((value * 100).rounded()))%"
    }
}

/// Moves to the nearest sixteenth, like the volume keys.
func steppedVolume(_ volume: Float, by steps: Int) -> Float {
    min(max((volume * 16).rounded() + Float(steps), 0), 16) / 16
}
