import CommandAPI
import SwiftUI

/// How the menu bar shows the commands of one group.
public struct MenuGroup {
    let symbol: String
    let items: () -> [Candidate]
    let hidden: (String) -> Bool

    /// `items` are added below the commands each time the menu opens. `hidden` tells which commands to leave out, and
    /// the group is left out if none remains.
    public init(
        _ symbol: String, items: @escaping () -> [Candidate] = { [] },
        hidden: @escaping (String) -> Bool = { _ in false }
    ) {
        self.symbol = symbol
        self.items = items
        self.hidden = hidden
    }
}

/// The menu bar item and its menu.
@MainActor public final class StatusMenu: NSObject, NSMenuDelegate {
    public var open: (String) -> Void = { _ in }
    /// The shortcut to show beside a command in the menu.
    public var key: (String) -> (key: String, modifiers: NSEvent.ModifierFlags)? = { _ in nil }
    public var mouseEnabled: () -> Bool = { false }
    public var pauseMouse: () -> Void = {}
    /// Set while the keyboard is paused.
    public var resumeKeyboard: (() -> Void)? { didSet { resumeItem.isHidden = resumeKeyboard == nil } }

    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let resumeItem = NSMenuItem(title: "Resume Keyboard", action: #selector(resumeKeys), keyEquivalent: "")
    private let pauseItem = NSMenuItem(
        title: "Restore and Stop Mouse Control", action: #selector(stopMouse), keyEquivalent: "")
    private var groups = [String: MenuGroup]()
    /// The tag of the items that a group adds while the menu opens.
    private static let added = 1

    public func microphoneIndicator(_ symbol: String?, description: String) {
        status.button?.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: description) }
            ?? .capeshiftMark
        status.button?.toolTip = symbol == nil ? nil : description
        status.button?.setAccessibilityLabel(symbol == nil ? "Capeshift" : description)
    }

    /// Builds the menu with a divider between sections. Commands with a group go into its submenu.
    public func install(_ sections: [[Descriptor]], groups: [String: MenuGroup]) {
        self.groups = groups
        status.button?.image = .capeshiftMark
        let menu = NSMenu()
        menu.delegate = self
        resumeItem.image = CommandIcon.menuImage("keyboard")
        resumeItem.target = self
        resumeItem.isHidden = true
        var submenus = [String: NSMenu]()
        for section in sections {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            for item in section {
                guard let group = item.group else {
                    add(item, to: menu)
                    continue
                }
                let submenu = submenus[group] ?? NSMenu(title: group)
                if submenus.updateValue(submenu, forKey: group) == nil {
                    submenu.delegate = self
                    let entry = menu.addItem(withTitle: group, action: nil, keyEquivalent: "")
                    entry.image = groups[group].flatMap { CommandIcon.menuImage($0.symbol) }
                    entry.submenu = submenu
                }
                if item.startsSection { submenu.addItem(.separator()) }
                add(item, to: submenu)
            }
        }
        menu.insertItem(resumeItem, at: 0)
        pauseItem.image = CommandIcon.menuImage("computermouse.fill")
        pauseItem.target = self
        menu.addItem(pauseItem)
        menu.addItem(.separator())
        let quit = menu.addItem(
            withTitle: "Quit Capeshift", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = CommandIcon.menuImage("power")
        status.menu = menu
    }

    private func add(_ item: Descriptor, to menu: NSMenu, id: String? = nil) {
        let entry = menu.addItem(withTitle: item.title, action: #selector(choose(_:)), keyEquivalent: "")
        if !item.symbol.isEmpty {
            entry.image = CommandIcon.menuImage(item.symbol)
        }
        entry.target = self
        entry.representedObject = id ?? item.id
    }

    /// Shortcuts can change in the settings after the menu is built.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        pauseItem.isHidden = !mouseEnabled()
        if let group = groups[menu.title] { updateAdded(group.items(), in: menu) }
        for entry in menu.items {
            if let submenu = entry.submenu, let group = groups[submenu.title] {
                for item in submenu.items {
                    if let id = item.representedObject as? String { item.isHidden = group.hidden(id) }
                }
                entry.isHidden = submenu.items.allSatisfy(\.isHidden)
            }
            guard let id = entry.representedObject as? String else { continue }
            let shortcut = key(id)
            entry.keyEquivalent = shortcut?.key ?? ""
            entry.keyEquivalentModifierMask = shortcut?.modifiers ?? []
        }
    }

    private func updateAdded(_ items: [Candidate], in menu: NSMenu) {
        for item in menu.items where item.tag == Self.added { menu.removeItem(item) }
        guard !items.isEmpty else { return }
        menu.addItem(.separator())
        menu.items.last?.tag = Self.added
        for item in items {
            add(item.info, to: menu, id: item.id)
            menu.items.last?.tag = Self.added
        }
    }

    @objc private func choose(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { open(id) }
    }

    @objc private func resumeKeys() { resumeKeyboard?() }
    @objc private func stopMouse() { pauseMouse() }
}
