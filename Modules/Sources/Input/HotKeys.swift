import Carbon
import CommandAPI
import SwiftUI

public struct Shortcut: Codable, Equatable {
    public let key: UInt32
    public let modifiers: UInt32
    public let label: String
    public static let palette = Shortcut(key: UInt32(kVK_Space), modifiers: UInt32(optionKey), label: "⌥ Space")

    func matches(_ other: Shortcut) -> Bool {
        key == other.key && modifiers == other.modifiers
    }

    private static let parts: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
        (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
    ]

    private static let named: [UInt32: String] = [
        UInt32(kVK_Space): "Space", UInt32(kVK_Return): "Return", UInt32(kVK_Delete): "Delete",
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
        UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
    ]

    private static let menuCharacters: [UInt32: Int] = [
        UInt32(kVK_Space): 0x20, UInt32(kVK_Return): NSCarriageReturnCharacter,
        UInt32(kVK_Delete): NSBackspaceCharacter,
        UInt32(kVK_LeftArrow): NSLeftArrowFunctionKey, UInt32(kVK_RightArrow): NSRightArrowFunctionKey,
        UInt32(kVK_UpArrow): NSUpArrowFunctionKey, UInt32(kVK_DownArrow): NSDownArrowFunctionKey,
    ]

    /// The key and modifiers in the form a menu item shows them.
    @MainActor var menuKey: (key: String, modifiers: NSEvent.ModifierFlags)? {
        let special = Self.menuCharacters[key].flatMap(UnicodeScalar.init).map { String(Character($0)) }
        // An uppercase letter would add Shift.
        guard let character = special ?? Self.character(key)?.lowercased() else { return nil }
        let flags = Self.parts.filter { modifiers & UInt32($0.1) != 0 }.map(\.0)
        return (character, NSEvent.ModifierFlags(flags))
    }

    // A letter or number on another keyboard layout can be punctuation here.
    private static func isSupported(_ code: UInt32) -> Bool {
        switch code {
        case 0...35, 37...47, 50, 65, 67, 69, 75, 78, 81...89, 91...95: true
        default: named[code] != nil
        }
    }

    @MainActor public static func synced(key: UInt32, modifiers: UInt32) throws -> Shortcut {
        let flags = parts.filter { modifiers & UInt32($0.1) != 0 }
        guard isSupported(key), modifiers & UInt32(controlKey | optionKey | cmdKey) != 0,
              flags.reduce(UInt32(0), { $0 | UInt32($1.1) }) == modifiers else {
            throw Failure.message("Invalid shortcut in synced settings.")
        }
        let name = named[key] ?? displayName(key) ?? "Key \(key)"
        return Shortcut(key: key, modifiers: modifiers, label: flags.map(\.2).joined() + " " + name)
    }

    @MainActor private static func displayName(_ key: UInt32) -> String? {
        character(key).flatMap { $0.allSatisfy({ $0.isLetter || $0.isNumber }) ? $0 : nil }
    }

    // Unlike the names above, these never make a key available for shortcuts.
    private static let otherNames: [Int: String] = [
        kVK_Escape: "Esc", kVK_Tab: "Tab", kVK_ForwardDelete: "Forward Delete",
        kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
        kVK_JIS_Eisu: "英数", kVK_JIS_Kana: "かな",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    @MainActor static func label(key: UInt32, modifiers: UInt32) -> String {
        let symbols = parts.filter { modifiers & UInt32($0.1) != 0 }.map(\.2).joined()
        let name = named[key] ?? otherNames[Int(key)] ?? character(key) ?? "Key \(key)"
        return symbols.isEmpty ? name : symbols + " " + name
    }

    @MainActor private static func character(_ key: UInt32) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = withExtendedLifetime(source) {
            UCKeyTranslate(UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self),
                UInt16(key), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let name = String(decoding: characters.prefix(length), as: UTF16.self).uppercased()
        return name.count == 1 ? name : nil
    }

    var primaryDown: Bool {
        guard let code = CGKeyCode(exactly: key) else { return false }
        return CGEventSource.keyState(.hidSystemState, key: code)
    }

    var physicallyDown: Bool {
        guard primaryDown else { return false }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(CGEventSource.flagsState(.hidSystemState).rawValue))
        return Self.parts.allSatisfy { modifiers & UInt32($0.1) == 0 || flags.contains($0.0) }
    }

    static func hasCommandModifier(_ event: NSEvent) -> Bool {
        !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
    }

    static func read(_ event: NSEvent) throws -> Shortcut {
        let flags = parts.filter { event.modifierFlags.contains($0.0) }
        let name = named[UInt32(event.keyCode)]
        let key = name ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        guard hasCommandModifier(event),
            name != nil || (key.count == 1 && key.allSatisfy({ $0.isLetter || $0.isNumber }))
        else {
            throw Failure.message(
                "Hold ⌘, ⌥, or ⌃ and press a letter, number, Space, arrow, Return, or Delete.")
        }
        // The Lock Screen command sends this key, so a command using it would run again.
        guard Int(event.keyCode) != kVK_ANSI_Q || flags.reduce(0, { $0 | $1.1 }) != controlKey | cmdKey else {
            throw Failure.message("macOS uses ⌃⌘ Q to lock the screen. Choose another shortcut.")
        }
        return Shortcut(
            key: UInt32(event.keyCode), modifiers: UInt32(flags.reduce(0) { $0 | $1.1 }),
            label: flags.map(\.2).joined() + " " + key)
    }
}

@MainActor public final class HotKeys: ObservableObject {
    public typealias Bindings = [String: Shortcut]
    public static let defaults = ["palette.open": Shortcut.palette]
    /// Without the palette, the user couldn't get back to most commands.
    static let alwaysOn: Set = ["palette.open"]
    @Published private var bindings: Bindings = [:]
    @Published private var errors = [String: String]()
    @Published public private(set) var recording: String?
    /// The item to show and record in the settings. They clear it when they do.
    @Published public var requested: String?
    @Published public private(set) var targets: [Candidate] = []
    /// The items the user turned off. They keep their shortcuts, but the keys aren't registered.
    @Published public private(set) var disabled: Set<String>
    private var monitor: Any?
    private var errorTarget: String?
    @Published private var recordingError: String?
    private var lookup = [String: Candidate]()
    private var handles = [String: EventHotKeyRef]()
    private var ids = [UInt32: String]()
    private var serial: UInt32 = 0
    private var handler: EventHandlerRef?
    /// Lets a visible panel use its own keys before a global shortcut runs.
    public var intercept: (Shortcut) -> Bool = { _ in false }
    public var cleaning = false {
        didSet {
            if cleaning, pressedToken != nil { resetHoldKey(); holdChanged(false) }
        }
    }
    public var reservedBy: (Shortcut) -> String? = { _ in nil }
    public var holdID: String?
    public var holdChanged: (Bool) -> Void = { _ in }
    public var cancelHold: () -> Void = {}
    private var pressedToken: UInt32?

    public var holdRegistration: UInt32? {
        guard let holdID, handles[holdID] != nil, recording == nil, !IsSecureEventInputEnabled() else { return nil }
        return ids.first { $0.value == holdID }?.key
    }

    public var holdPrimaryDown: Bool {
        guard let holdID else { return false }
        return bindings[holdID]?.primaryDown == true
    }

    public var holdDown: Bool {
        guard let holdID else { return false }
        return bindings[holdID]?.physicallyDown == true
    }

    private func receive(_ token: UInt32, down: Bool) {
        guard !cleaning, let id = ids[token] else { return }
        guard id == holdID else {
            if down { pressed(id) }
            return
        }
        if down {
            if recording != nil { pressed(id); return }
            guard pressedToken == nil, token == holdRegistration else { return }
            pressedToken = token
        } else {
            guard pressedToken == token else { return }
            pressedToken = nil
        }
        holdChanged(down)
    }

    public func resetHoldKey() { pressedToken = nil }

    private func stopHold() {
        pressedToken = nil
        cancelHold()
    }

    private let save: (Bindings) throws -> Void
    private let saveDisabled: (Set<String>) throws -> Void
    private let send: (String) -> Void

    public init(
        _ initial: Bindings, available: [Candidate], disabled: Set<String> = [],
        save: @escaping (Bindings) throws -> Void,
        saveDisabled: @escaping (Set<String>) throws -> Void = { _ in }, send: @escaping (String) -> Void
    ) {
        self.disabled = disabled.subtracting(Self.alwaysOn)
        self.save = save
        self.saveDisabled = saveDisabled
        self.send = send
        bindings = initial
        var specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, pointer in
                guard let pointer, let event else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
                guard status == noErr, key.signature == 0x534B_3330 else { return OSStatus(eventNotHandledErr) }
                MainActor.assumeIsolated {
                    let owner = Unmanaged<HotKeys>.fromOpaque(pointer).takeUnretainedValue()
                    owner.receive(key.id, down: GetEventKind(event) == kEventHotKeyPressed)
                }
                return noErr
            }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
        updateTargets(available)
    }

    public func updateTargets(_ items: [Candidate]) {
        var available = [String: Candidate]()
        var unique = [Candidate]()
        for item in items where item.allowsShortcut && available[item.id] == nil {
            available[item.id] = item
            unique.append(item)
        }
        for id in lookup.keys where available[id] == nil {
            if id == holdID { stopHold() }
            if let old = handles.removeValue(forKey: id) { UnregisterEventHotKey(old) }
            errors[id] = nil
            if recording == id { stopRecording() }
        }
        ids = ids.filter { available[$0.value] != nil }
        lookup = available
        targets = unique
        for id in bindings.keys.sorted() where available[id] != nil && isEnabled(id) && handles[id] == nil {
            guard let shortcut = bindings[id] else { continue }
            do {
                try checkConflict(shortcut, for: id, in: bindings, registeredOnly: true)
                handles[id] = try register(shortcut, for: id)
                errors[id] = nil
            } catch { errors[id] = error.localizedDescription }
        }
    }

    public func target(_ id: String) -> Candidate? { lookup[id] }

    public func isWindowCommand(_ id: String) -> Bool { lookup[id].map(ShortcutCategory.init) == .window }

    func isEnabled(_ id: String) -> Bool { !disabled.contains(id) }

    /// Saves the change first. A key that another app took in the meantime shows an error, and its item stays on.
    func setEnabled(_ ids: [String], _ on: Bool) throws {
        stopRecording()
        let changed = Set(ids).subtracting(Self.alwaysOn)
        let next = on ? disabled.subtracting(changed) : disabled.union(changed)
        guard next != disabled else { return }
        try saveDisabled(next)
        if let holdID, next.contains(holdID) { stopHold() }
        disabled = next
        for id in next {
            if let handle = handles.removeValue(forKey: id) { UnregisterEventHotKey(handle) }
            errors[id] = nil
        }
        self.ids = self.ids.filter { !next.contains($0.value) }
        updateTargets(targets)
    }

    func pressed(_ id: String) {
        if recording != nil, let shortcut = bindings[id] {
            finishRecording(shortcut)
        } else if bindings[id].map(intercept) != true {
            send(id)
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let handler { RemoveEventHandler(handler) }
        for handle in handles.values { UnregisterEventHotKey(handle) }
    }

    func hasBinding(_ id: String) -> Bool { bindings[id] != nil }

    public func label(_ id: String) -> String? { handles[id] == nil ? nil : bindings[id]?.label }

    public func menuKey(_ id: String) -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        handles[id] == nil ? nil : bindings[id]?.menuKey
    }

    private func register(_ shortcut: Shortcut, for id: String) throws -> EventHotKeyRef {
        serial += 1
        var ref: EventHotKeyRef?
        let token = EventHotKeyID(signature: 0x534B_3330, id: serial)
        guard handler != nil,
            RegisterEventHotKey(
                shortcut.key, shortcut.modifiers, token,
                GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref) == noErr, let ref
        else {
            throw Failure.message("\(shortcut.label) is unavailable. Check other apps or choose another shortcut.")
        }
        ids[serial] = id
        return ref
    }

    public var acceptsBoundCommand: (Candidate) -> Bool = { _ in false }

    public func canAssignToMouse(_ item: Candidate) -> Bool {
        item.id != holdID && isEnabled(item.id) && ((item.info.input == .none && item.value.kind == .none) || acceptsBoundCommand(item))
    }

    var missingApplications: [String] {
        bindings.keys.filter { $0.hasPrefix("/") && lookup[$0] == nil }.sorted()
    }

    var missingShortcuts: [String] {
        bindings.keys.filter { Self.isAppleShortcut($0) && lookup[$0] == nil }.sorted()
    }

    /// Deleting a command frees its key. These belong to commands that can’t be read or that another Mac didn’t share.
    var missingAICommands: [String] {
        bindings.keys.filter { Self.isAICommand($0) && lookup[$0] == nil }.sorted()
    }

    private static func isAICommand(_ id: String) -> Bool { id.hasPrefix("ai:") }

    private static func isAppleShortcut(_ id: String) -> Bool { id.hasPrefix("shortcut:") }

    /// The title of an item, also if it is missing. The name of a missing shortcut or AI command isn’t known.
    func title(_ id: String) -> String {
        if let item = lookup[id] { return item.info.title }
        if Self.isAppleShortcut(id) { return "Unavailable Shortcut" }
        if Self.isAICommand(id) { return "Unavailable AI Command" }
        return URL(fileURLWithPath: id).lastPathComponent
    }

    func title(using stroke: KeyStroke) -> String? {
        bindings.first { $0.value.key == stroke.key && $0.value.modifiers == stroke.modifiers }
            .map { title($0.key) }
    }

    func savedLabel(_ id: String) -> String? { bindings[id]?.label }

    private func checkAvailable(_ shortcut: Shortcut, for id: String, in bindings: Bindings) throws {
        if let owner = reservedBy(shortcut) {
            throw Failure.message("\(shortcut.label) is reserved by \(owner). Review it in Sync.")
        }
        try checkConflict(shortcut, for: id, in: bindings, registeredOnly: false)
    }

    private func checkConflict(
        _ shortcut: Shortcut, for id: String, in bindings: Bindings, registeredOnly: Bool
    ) throws {
        for other in bindings.keys.sorted() where other != id {
            if registeredOnly && handles[other] == nil { continue }
            guard bindings[other]?.matches(shortcut) == true else { continue }
            throw Failure.message("\(shortcut.label) is assigned to \(title(other)). Remove that shortcut first.")
        }
    }

    // Keep existing registrations alive until every new key and the local commit succeed.
    public func replaceBindings(
        _ incoming: Bindings?, disabled disabledIDs: Set<String>? = nil, commit: () throws -> Void
    ) throws {
        let next = incoming ?? bindings
        let nextDisabled = disabledIDs?.subtracting(Self.alwaysOn) ?? disabled
        guard recording == nil else { throw Failure.message("Finish recording a shortcut first.") }
        var replacements = [String: EventHotKeyRef]()
        var reassigned = [UInt32: String]()
        var added = [EventHotKeyRef]()
        var remainingErrors = [String: String]()
        let previousIDs = ids
        do {
            var seen = Set<UInt64>()
            for (id, shortcut) in next {
                let chord = UInt64(shortcut.modifiers) << 32 | UInt64(shortcut.key)
                guard seen.insert(chord).inserted else {
                    throw Failure.message("Duplicate shortcut: \(shortcut.label)")
                }
                guard lookup[id] != nil, !nextDisabled.contains(id) else { continue }
                if let error = errors[id], handles[id] == nil, bindings[id]?.matches(shortcut) == true {
                    remainingErrors[id] = error
                    continue
                }
                if let token = previousIDs.first(where: { bindings[$0.value]?.matches(shortcut) == true }),
                   let handle = handles[token.value] {
                    replacements[id] = handle
                    reassigned[token.key] = id
                } else {
                    let handle: EventHotKeyRef
                    do { handle = try register(shortcut, for: id) }
                    catch where disabled.contains(id) && bindings[id]?.matches(shortcut) == true {
                        // Re-enabling an existing shortcut can leave a local conflict, just like setEnabled.
                        remainingErrors[id] = error.localizedDescription
                        continue
                    }
                    added.append(handle)
                    replacements[id] = handle
                    reassigned[serial] = id
                }
            }
            try commit()
        } catch {
            for handle in added { UnregisterEventHotKey(handle) }
            ids = previousIDs
            throw error
        }
        if let holdID, next[holdID] != bindings[holdID] || nextDisabled.contains(holdID) { stopHold() }
        for (token, id) in previousIDs where reassigned[token] == nil {
            if let handle = handles[id] { UnregisterEventHotKey(handle) }
        }
        handles = replacements
        ids = reassigned
        bindings = next
        disabled = nextDisabled
        errors = remainingErrors
    }

    /// Adds the free shortcuts in one save and describes the ones it had to skip.
    public func assign(_ preset: Bindings) throws -> (added: Int, skipped: [String]) {
        guard recording == nil else { throw Failure.message("Finish recording a shortcut first.") }
        let previousIDs = ids
        var next = bindings
        var added = [String: EventHotKeyRef]()
        var skipped = [String]()
        for (id, shortcut) in preset.sorted(by: { title($0.key) < title($1.key) }) {
            if bindings[id]?.matches(shortcut) == true { continue }
            do {
                guard lookup[id] != nil else { throw Failure.invalid }
                guard isEnabled(id) else { throw Failure.message("Turned off in Settings.") }
                if let current = bindings[id] {
                    throw Failure.message("Already assigned to \(current.label).")
                }
                try checkAvailable(shortcut, for: id, in: next)
                added[id] = try register(shortcut, for: id)
                next[id] = shortcut
            } catch { skipped.append("\(title(id)): \(error.localizedDescription)") }
        }
        guard !added.isEmpty else { return (0, skipped) }
        do { try save(next) } catch {
            for handle in added.values { UnregisterEventHotKey(handle) }
            ids = previousIDs
            throw error
        }
        handles.merge(added) { _, new in new }
        bindings = next
        return (added.count, skipped)
    }

    func change(_ id: String, _ shortcut: Shortcut?) throws {
        guard lookup[id] != nil || (shortcut == nil && bindings[id] != nil) else { throw Failure.invalid }
        if let shortcut {
            guard isEnabled(id) else { throw Failure.invalid }
            try checkAvailable(shortcut, for: id, in: bindings)
        }
        if shortcut == bindings[id], handles[id] != nil {
            errors[id] = nil
            return
        }
        let newRef = try shortcut.map { try register($0, for: id) }
        var next = bindings
        next[id] = shortcut
        do { try save(next) } catch {
            if let newRef {
                UnregisterEventHotKey(newRef)
                ids[serial] = nil
            }
            throw error
        }
        if id == holdID { stopHold() }
        if let old = handles[id] { UnregisterEventHotKey(old) }
        ids = ids.filter { $0.value != id || (newRef != nil && $0.key == serial) }
        handles[id] = newRef
        bindings = next
        errors[id] = nil
        if !errors.isEmpty { updateTargets(targets) }
    }

    public var hasConflict: Bool { !errors.isEmpty }
    public var conflictsOnlyInWindows: Bool { hasConflict && errors.keys.allSatisfy(isWindowCommand) }

    func message(for id: String) -> String? {
        errorTarget == id ? recordingError : errors[id]
    }

    func record(_ id: String) {
        guard !cleaning else {
            return showError(Failure.message("Resume the keyboard before recording."), for: id)
        }
        let previous = recording
        stopRecording()
        guard previous != id, lookup[id] != nil, isEnabled(id) else { return }
        stopHold()
        recording = id
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording != nil else { return event }
            if event.keyCode == kVK_Escape {
                self.stopRecording()
            } else if event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete,
                !Shortcut.hasCommandModifier(event)
            {
                self.finishRecording(nil)
            } else if !event.isARepeat {
                do { self.finishRecording(try Shortcut.read(event)) } catch { self.showError(error, for: id) }
            }
            return nil
        }
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        recordingError = nil
        errorTarget = nil
    }

    /// Removes the shortcut of an item that is about to be deleted. Does nothing without one.
    public func release(_ id: String, commit: (Bindings?) throws -> Void) throws {
        if recording == id { stopRecording() }
        guard hasBinding(id) else { return try commit(nil) }
        var next = bindings
        next[id] = nil
        try replaceBindings(next) { try commit(next) }
    }

    public func release(_ id: String) throws {
        if recording == id { stopRecording() }
        if hasBinding(id) { try change(id, nil) }
    }

    func remove(_ id: String) {
        stopRecording()
        do { try change(id, nil) } catch { showError(error, for: id) }
    }

    private func finishRecording(_ shortcut: Shortcut?) {
        guard let id = recording else { return }
        do {
            try change(id, shortcut)
            stopRecording()
        } catch { showError(error, for: id) }
    }

    private func showError(_ error: Error, for id: String) {
        errorTarget = id
        recordingError = error.localizedDescription
    }
}
