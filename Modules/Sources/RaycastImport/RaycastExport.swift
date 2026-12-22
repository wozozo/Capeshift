import Carbon
import Foundation

/// The settings in a Raycast export that Capeshift also has. Items that can’t be read are left out.
public struct RaycastExport: Sendable, Equatable {
    public struct Snippet: Sendable, Equatable {
        public let name: String
        public let text: String
        public let keyword: String?
    }

    public struct Quicklink: Sendable, Equatable {
        public let name: String
        /// May contain Raycast's placeholders.
        public let link: String
        public let alias: String?
        /// Whether it opens in a chosen app.
        public let opensWith: Bool
    }

    /// A key code with Carbon modifiers.
    public struct Key: Sendable, Equatable {
        public let key: UInt32
        public let modifiers: UInt32
    }

    public internal(set) var snippets = [Snippet]()
    public internal(set) var quicklinks = [Quicklink]()
    /// By Capeshift command identifier or application path.
    public internal(set) var shortcuts = [String: Key]()
    public internal(set) var expandsSnippets = false
    /// The input source Raycast switches to when it opens.
    public internal(set) var inputSource: String?
    /// Application paths.
    public internal(set) var historyExclusions = [String]()
    public internal(set) var snippetExclusions = [String]()

    init() {}
}

extension RaycastExport: Decodable {
    public init(from decoder: Decoder) throws {
        let root = try Root(from: decoder)
        snippets = root.snippets?.snippets.items.map { Snippet(name: $0.title, text: $0.text, keyword: $0.keyword) } ?? []
        let commands = root.settings?.commands?.items ?? []
        quicklinks = root.quicklinks?.value?.quicklinks.items.map { item in
            let alias = commands.first { Self.quicklink($0.id) == item.id.lowercased() }?.alias
            return Quicklink(name: item.name, link: item.link, alias: alias, opensWith: item.openWith != nil)
        } ?? []
        guard let settings = root.settings else { return }
        let general = settings.general?.value
        inputSource = general?.enforcedInputSourceId
        for command in commands where command.enabled != false {
            if let id = Self.target(command.id), let key = command.macosHotkey?.key { shortcuts[id] = key }
        }
        if let key = general?.globalHotkey?.value?.key { shortcuts["palette.open"] = key }
        for item in settings.internalExtensions?.items ?? [] where item.enabled != false {
            let paths = (item.meta?.disabledApplications?.items ?? []).filter { $0.os == "macos" }.map(\.raycastAppId)
            switch item.id {
            case "e:r:snippets":
                expandsSnippets = item.meta?.autoExpansionEnabled == true
                snippetExclusions = paths
            case "e:r:clipboard-history": historyExclusions = paths
            default: break
            }
        }
    }

    private static let windows = [
        "leftHalf": "left", "rightHalf": "right", "topHalf": "top", "bottomHalf": "bottom",
        "topLeftQuarter": "topLeft", "topRightQuarter": "topRight",
        "bottomLeftQuarter": "bottomLeft", "bottomRightQuarter": "bottomRight",
        "firstThird": "firstThird", "centerThird": "centerThird", "lastThird": "lastThird",
        "firstTwoThird": "firstTwoThirds", "lastTwoThird": "lastTwoThirds",
        "maximize": "maximize", "center": "center", "restore": "restore",
        "movePreviousDisplay": "previousDisplay", "moveNextDisplay": "nextDisplay",
    ]

    /// The lowercase identifier of the quicklink that a Raycast command opens, if it opens one.
    private static func quicklink(_ id: String) -> String? {
        guard id.hasPrefix("c:r:quicklinks::"), let separator = id.range(of: "::=::") else { return nil }
        return id[separator.upperBound...].lowercased()
    }

    /// The Capeshift command or application for a Raycast command, if there is one.
    private static func target(_ id: String) -> String? {
        func suffix(_ prefix: String) -> String? { id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : nil }
        if let path = suffix("c:r:applications::*::application::=::") { return path.hasPrefix("/") ? path : nil }
        if let name = suffix("c:r:window-management::-::") { return windows[name].map { "window." + $0 } }
        return [
            "c:r:clipboard-history::-::history": "clipboard.history",
            "c:r:snippets::-::searchSnippets": "snippets.search",
        ][id]
    }
}

/// A value that is nil when it has an unknown form.
private struct Attempt<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) { value = try? Value(from: decoder) }
}

/// An array that skips the elements it can’t read.
private struct Lenient<Element: Decodable>: Decodable {
    let items: [Element]
    init(from decoder: Decoder) throws { items = try [Attempt<Element>](from: decoder).compactMap(\.value) }
}

private struct Root: Decodable {
    struct Snippets: Decodable {
        struct Item: Decodable {
            let title, text: String
            let keyword: String?
        }
        let snippets: Lenient<Item>
    }

    struct Quicklinks: Decodable {
        struct Item: Decodable {
            let id, name, link: String
            let openWith: String?
        }
        let quicklinks: Lenient<Item>
    }

    struct Settings: Decodable {
        struct General: Decodable {
            let globalHotkey: Attempt<Hotkey>?
            let enforcedInputSourceId: String?
        }
        struct Command: Decodable {
            let id: String
            let enabled: Bool?
            let alias: String?
            let macosHotkey: Hotkey?
        }
        struct Extension: Decodable {
            struct Meta: Decodable {
                struct App: Decodable { let os, raycastAppId: String }
                let autoExpansionEnabled: Bool?
                let disabledApplications: Lenient<App>?
            }
            let id: String
            let enabled: Bool?
            let meta: Meta?
        }
        let general: Attempt<General>?
        let commands: Lenient<Command>?
        let internalExtensions: Lenient<Extension>?
    }

    let snippets: Snippets?
    let quicklinks: Attempt<Quicklinks>?
    let settings: Settings?
}

/// Only a key with modifiers has a Carbon equivalent. Taps of a modifier alone don’t.
private struct Hotkey: Decodable {
    struct Kind: Decodable {
        struct Shortcut: Decodable {
            struct Modifier: Decodable { let modifier: String }
            struct Key: Decodable {
                struct Character: Decodable { let equivalent: String? }
                let code: UInt32?
                let keyType: Character?
            }
            let modifiers: [Modifier]
            let key: Key
        }
        let shortcut: Shortcut?
    }
    let kind: Kind

    var key: RaycastExport.Key? {
        guard let shortcut = kind.shortcut else { return nil }
        let names = ["Ctrl": controlKey, "Alt": optionKey, "Shift": shiftKey, "Meta": cmdKey]
        let flags = shortcut.modifiers.compactMap { names[$0.modifier] }
        // Space is the only character whose key is the same on every layout.
        let space = shortcut.key.keyType?.equivalent == " " ? UInt32(kVK_Space) : nil
        guard flags.count == shortcut.modifiers.count, let code = shortcut.key.code ?? space else { return nil }
        return .init(key: code, modifiers: UInt32(flags.reduce(0, |)))
    }
}
