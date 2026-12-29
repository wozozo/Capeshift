import AppKit
import AVFoundation
import CommandAPI
import CoreAudio

public enum AudioDirection: String, CaseIterable, Sendable, Codable {
    case output, input

    public var label: String { rawValue.capitalized }
    var scope: UInt32 { self == .input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput }
    var selector: UInt32 {
        self == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
    }
    var symbol: String { self == .input ? "mic" : "speaker.wave.2" }
    var actionID: String { "audio.set" + label }

    func descriptor(_ title: String, current: Bool = false) -> Descriptor {
        Descriptor(actionID, title, current ? "checkmark.circle.fill" : symbol, aliases: ["audio", label],
            input: .text, visible: false, allowsShortcut: true, group: "Audio")
    }
}

public struct AudioRoute: Sendable, Equatable, Codable {
    let uid: String
    var name: String
    let direction: AudioDirection
    var transport = ""
    var current = false
    var relatedInput: String?
    var supportsVolume: Bool?

    var candidate: Candidate {
        let key = Data(uid.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
        let title = [name, direction.label, transport, current ? "Current" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return Candidate(direction.descriptor(title, current: current), value: .text(uid),
            id: "audio." + direction.rawValue + "." + key, verb: "Switch")
    }
}

private let systemID = AudioObjectID(kAudioObjectSystemObject)

private func property<T>(_ device: AudioDeviceID, _ selector: UInt32, _ initial: T,
    scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> T? {
    var address = AudioControl.address(selector, scope)
    var size = UInt32(MemoryLayout<T>.size)
    var value = initial
    let status = withUnsafeMutablePointer(to: &value) {
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
    }
    return status == noErr ? value : nil
}

func stringProperty(_ device: AudioDeviceID, _ selector: UInt32) -> String? {
    let empty: Unmanaged<CFString>? = nil
    return (property(device, selector, empty) ?? nil)?.takeRetainedValue() as String?
}

private func transport(_ device: AudioDeviceID) -> String {
    switch property(device, kAudioDevicePropertyTransportType, UInt32(0)) {
    case kAudioDeviceTransportTypeBuiltIn: "Built-in"
    case kAudioDeviceTransportTypeUSB: "USB"
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "Bluetooth"
    case kAudioDeviceTransportTypeAirPlay: "AirPlay"
    case kAudioDeviceTransportTypeHDMI: "HDMI"
    case kAudioDeviceTransportTypeVirtual: "Virtual"
    default: ""
    }
}

private actor AudioHardware: AudioRouting {
    private func deviceIDs(_ device: AudioDeviceID, _ selector: UInt32) throws -> [AudioDeviceID] {
        var address = AudioControl.address(selector, kAudioObjectPropertyScopeGlobal)
        var size: UInt32 = 0
        let failure = Failure.message("Couldn’t list audio devices.")
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { throw failure }
        if size == 0 { return [] }
        let stride = MemoryLayout<AudioDeviceID>.stride
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &ids) == noErr else { throw failure }
        return Array(ids.prefix(Int(size) / stride))
    }

    func devices() throws -> [(AudioDeviceID, AudioRoute)] {
        let ids = try deviceIDs(systemID, kAudioHardwarePropertyDevices)
        var result = [(AudioDeviceID, AudioRoute)]()
        for direction in AudioDirection.allCases {
            let current = try? AudioControl(direction).device
            for id in ids {
                guard property(id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) == 1,
                    property(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, UInt32(0), scope: direction.scope) == 1,
                    let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                    let name = stringProperty(id, kAudioObjectPropertyName)
                else { continue }
                result.append((id, AudioRoute(uid: uid, name: name, direction: direction,
                    transport: transport(id), current: id == current,
                    supportsVolume: AudioControl(device: id, direction: direction).supportsVolume)))
            }
        }
        let inputs = result.filter { $0.1.direction == .input }
        for index in result.indices where result[index].1.direction == .output {
            let id = result[index].0
            let related = (try? deviceIDs(id, kAudioDevicePropertyRelatedDevices)) ?? []
            let matches = inputs.filter { $0.0 == id || related.contains($0.0) }
            if matches.count == 1 { result[index].1.relatedInput = matches[0].1.uid }
        }
        return result
    }

    func select(_ direction: AudioDirection, uid: String) async throws -> String {
        guard let (id, route) = try devices().first(where: { $0.1.direction == direction && $0.1.uid == uid })
        else { throw Failure.message("Audio device disconnected.") }
        if !route.current {
            var address = AudioControl.address(direction.selector, kAudioObjectPropertyScopeGlobal)
            var target = id
            guard AudioObjectSetPropertyData(systemID, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: id)), &target) == noErr
            else { throw Failure.message("Couldn’t switch to " + route.name + ".") }
        }
        for _ in 0...40 {
            if let selected = try? AudioControl(direction).device,
                stringProperty(selected, kAudioDevicePropertyDeviceUID) == uid {
                return direction.label + " · " + route.name
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure.message("Couldn’t verify " + direction.rawValue + " switch.")
    }

    func inventory() throws -> [AudioRoute] { try devices().map(\.1) }

    private func control(_ route: AudioRoute) throws -> AudioControl {
        guard let id = try devices().first(where: { $0.1.uid == route.uid && $0.1.direction == route.direction })?.0
        else { throw Failure.message("Device disconnected: " + route.name) }
        return AudioControl(device: id, direction: route.direction)
    }

    func level(_ route: AudioRoute) throws -> Float { try control(route).volume() }

    private func verifyMute(_ value: Bool, on control: AudioControl) async throws {
        for attempt in 0...12 {
            if (try? control.muted()) == value { return }
            if attempt < 12 { try await Task.sleep(for: .milliseconds(25)) }
        }
        throw Failure.message("Couldn’t verify microphone mute. Check the current input.")
    }

    func setLevel(_ value: Float, on route: AudioRoute) async throws {
        let target = try control(route)
        let protectMute = route.direction == .input && ((try? target.muted()) == true)
        try target.setVolume(value)
        if protectMute, (try? target.muted()) != true {
            try target.setMuted(true)
            try await verifyMute(true, on: target)
        }
    }

    func toggleInput() async throws -> String {
        let input = try AudioControl(.input)
        let mute = try !input.muted()
        let name = stringProperty(input.device, kAudioObjectPropertyName) ?? "Default input"
        guard try AudioControl(.input).device == input.device else { throw Failure.message("Input changed. Try again.") }
        try input.setMuted(mute)
        try await verifyMute(mute, on: input)
        guard try AudioControl(.input).device == input.device
        else { throw Failure.message("Couldn’t verify microphone mute. Check the current input.") }
        return name + (mute ? " · Muted" : " · Unmuted")
    }
}

struct AudioLink: Codable, Equatable, Identifiable {
    let id: String
    var output: String?
    var input: String?
    var title: String
    var outputLevel: Int?
    var inputLevel: Int?
    var named: Bool?

    init(title: String, output: String?, input: String?) {
        id = UUID().uuidString
        self.title = title
        self.output = output
        self.input = input
        named = true
    }

    init(output: AudioRoute, input: AudioRoute, automatic: Bool = false) {
        id = automatic ? output.candidate.id + "." + input.candidate.id : UUID().uuidString
        self.output = output.uid
        self.input = input.uid
        title = output.name + " + " + input.name
    }

    static func descriptor(_ title: String) -> Descriptor {
        Descriptor("audio.applyProfile", title, "link", aliases: ["audio", "linked devices"],
            input: .text, visible: false, allowsShortcut: true, group: "Audio")
    }

    var candidate: Candidate {
        Candidate(Self.descriptor(title), value: .text(id), id: "audio.profile." + id, verb: "Switch")
    }

    func available(in routes: [AudioRoute]) -> Bool {
        (output != nil || input != nil)
            && (output == nil || routes.contains { $0.direction == .output && $0.uid == output })
            && (input == nil || routes.contains { $0.direction == .input && $0.uid == input })
    }
}

public struct AudioPreferences: Codable, Equatable {
    var immediate = true
    var notifications = true
    var speak = false
    var favorites = Set<String>()
    var links = [AudioLink]()
    var holdMode: HoldMode?
    var levels: [String: Int]?
    var nicknames: [String: String]?

    mutating func store(_ profile: AudioLink) throws {
        var item = profile
        item.title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.title.isEmpty, item.input != nil || item.output != nil else {
            throw Failure.message("Enter a name and choose at least one device.")
        }
        guard !links.contains(where: { $0.id != item.id && $0.title.localizedCaseInsensitiveCompare(item.title) == .orderedSame })
        else { throw Failure.message("Choose a different profile name.") }
        if item.input == nil { item.inputLevel = nil }
        if item.output == nil { item.outputLevel = nil }
        guard [item.inputLevel, item.outputLevel].compactMap({ $0 }).allSatisfy({ (0...100).contains($0) })
        else { throw Failure.message("Use a volume between 0 and 100%.") }
        if let index = links.firstIndex(where: { $0.id == item.id }) { links[index] = item }
        else { links.append(item) }
    }

    public init() {}
}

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

@MainActor public final class AudioDevices: ObservableObject {
    public let microphone = Microphone()
    private let hardware = AudioHardware()
    @Published private(set) var routes = [AudioRoute]()
    @Published private(set) var preferences = AudioPreferences()
    public var save: (AudioPreferences) throws -> Void = { _ in }
    public var openSettings: @MainActor () -> Void = {}
    private var announced: [AudioDirection: String]?
    private var feedback: Task<Void, Never>?
    private lazy var speech = AVSpeechSynthesizer()

    public func load(_ value: AudioPreferences) {
        preferences = value
    }

    func remove(_ pair: AudioLink, commit: (String, AudioPreferences) throws -> Void) throws {
        var next = preferences
        next.links.removeAll { $0.id == pair.id }
        try commit(pair.candidate.id, next)
        preferences = next
        keyboardIDs.remove(pair.candidate.id)
        remember(keyboardIDs)
        changed()
    }

    func update(_ change: (inout AudioPreferences) throws -> Void) throws {
        var next = preferences
        try change(&next)
        try save(next)
        let renamed = preferences.nicknames != next.nicknames
        preferences = next
        if renamed { reload() }
        changed()
    }

    private var confirmed = [AudioDirection: String]()

    private func announceChanges() {
        feedback?.cancel()
        let current = routes.filter(\.current)
        let ids = Dictionary(uniqueKeysWithValues: current.map { ($0.direction, $0.uid) })
        guard let previous = announced else { announced = ids; return }
        guard !busy else { return }
        feedback = Task {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !busy else { return }
            announced = ids
            let changes = current.filter { previous[$0.direction] != $0.uid }
            let external = changes.filter { confirmed[$0.direction] != $0.uid }
            confirmed.removeAll()
            guard !changes.isEmpty else { return }
            let message = changes.map { $0.direction.label + " · " + $0.name }.joined(separator: "   ")
            if preferences.notifications && !external.isEmpty {
                notice(external.map { $0.direction.label + " · " + $0.name }.joined(separator: "   "))
            }
            if preferences.speak {
                speech.stopSpeaking(at: .immediate)
                speech.speak(AVSpeechUtterance(string: message))
            }
        }
    }
    private var saved = [String: String]()
    public var saveLabels: (AudioLabels) throws -> Void = { _ in }
    public var labelError: (String) -> Void = { _ in }
    private var refresh: Task<Void, Never>?
    @Published private(set) var busy = false
    private var listeners = [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)]()
    public var changed: () -> Void = {}
    public var choose: @MainActor (AudioDirection, Invocation) -> Void = { _, _ in }
    public var notice: (String) -> Void = { _ in }
    @Published public private(set) var error: String?

    public init() {}

    private var keyboardIDs = Set<String>()
    private var mouseIDs = Set<String>()

    public func rememberMouse(_ ids: Set<String>) {
        mouseIDs = ids
        remember(keyboardIDs)
    }

    public func restore(_ labels: AudioLabels, bound: Set<String>, mouse: Set<String> = []) {
        mouseIDs = mouse
        saved = labels.titles
        remember(bound, persist: false)
    }

    public func remember(_ bound: Set<String>, persist: Bool = true) {
        keyboardIDs = bound
        var next = [String: String]()
        for id in bound.union(mouseIDs) where Self.isDeviceTarget(id) {
            next[id] = saved[id] ?? (id.hasPrefix("audio.profile.") ? "Linked Devices" : "Audio Device")
        }
        for route in routes where next[route.id] != nil { next[route.id] = route.name + " · " + route.direction.label }
        for pair in links where next[pair.candidate.id] != nil { next[pair.candidate.id] = pair.title }
        guard next != saved else { return }
        let removed = saved.keys.contains { next[$0] == nil }
        saved = next
        guard persist else { return }
        // Let HotKeys finish removing the registration before replacing its targets.
        if removed { Task { @MainActor [weak self] in self?.changed() } }
        do { try saveLabels(AudioLabels(titles: saved)) }
        catch { labelError("Couldn’t save audio device labels. " + error.localizedDescription) }
    }

    public static func isDeviceTarget(_ id: String) -> Bool {
        id.hasPrefix("audio.output.") || id.hasPrefix("audio.input.") || id.hasPrefix("audio.profile.")
    }

    var links: [AudioLink] {
        Self.related(in: routes).filter { automatic in
            !preferences.links.contains { $0.named != true && $0.output == automatic.output && $0.input == automatic.input }
        } + preferences.links
    }

    static func related(in routes: [AudioRoute]) -> [AudioLink] {
        routes.filter { $0.direction == .output }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .compactMap { output in
                guard let uid = output.relatedInput,
                    let input = routes.first(where: { $0.direction == .input && $0.uid == uid }) else { return nil }
                return AudioLink(output: output, input: input, automatic: true)
            }
    }

    public var shortcutTargets: [Candidate] {
        let active = routes.map(\.candidate) + links.map(\.candidate)
        let ids = Set(active.map(\.id))
        let unavailable = saved.keys.sorted().compactMap { id -> Candidate? in
            guard !ids.contains(id), let title = saved[id] else { return nil }
            return Candidate(Self.disconnected(title + " · Disconnected"), value: .text(id), id: id)
        }
        return [Microphone.shortcut] + active + unavailable
    }

    public func start() {
        guard listeners.isEmpty else { return }
        microphone.start()
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyServiceRestarted] {
            var address = AudioControl.address(selector, kAudioObjectPropertyScopeGlobal)
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in self?.reload() }
            }
            if AudioObjectAddPropertyListenerBlock(systemID, &address, .main, listener) == noErr {
                listeners.append((address, listener))
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reload),
            name: NSWorkspace.didWakeNotification, object: nil)
        reload()
    }

    deinit {
        for (var address, listener) in listeners {
            AudioObjectRemovePropertyListenerBlock(systemID, &address, .main, listener)
        }
    }

    @objc public func reload() {
        refresh?.cancel()
        refresh = Task {
            do {
                let found = try await hardware.devices().map(\.1)
                guard !Task.isCancelled else { return }
                let next = Self.ordered(found.map { route in
                    var item = route
                    if let nickname = preferences.nicknames?[route.candidate.id] { item.name = nickname }
                    return item
                })
                guard routes != next || error != nil else {
                    if !busy && announced != nil { announceChanges() }
                    return
                }
                if Set(routes.filter(\.current).map(\.id)) != Set(next.filter(\.current).map(\.id)) {
                    microphone.interrupt("The default audio device changed.")
                }
                error = nil
                routes = next
                announceChanges()
            } catch {
                guard !Task.isCancelled else { return }
                microphone.interrupt("Couldn’t read the audio devices.")
                routes = []
                self.error = error.localizedDescription
            }
            remember(keyboardIDs)
            changed()
        }
    }

    static func ordered(_ routes: [AudioRoute]) -> [AudioRoute] {
        let groups = Dictionary(grouping: routes) { [$0.name, $0.direction.rawValue, $0.transport] }
        return routes.map { route in
            guard let matches = groups[[route.name, route.direction.rawValue, route.transport]], matches.count > 1,
                let index = matches.map(\.uid).sorted().firstIndex(of: route.uid)
            else { return route }
            return AudioRoute(uid: route.uid, name: route.name + " (" + String(index + 1) + ")",
                direction: route.direction, transport: route.transport, current: route.current, relatedInput: route.relatedInput,
                supportsVolume: route.supportsVolume)
        }.sorted {
            if $0.current != $1.current { return $0.current }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public var candidates: [Candidate] {
        routes.map(\.candidate) + links.filter { $0.available(in: routes) }.map(\.candidate)
    }

    func devices(_ direction: AudioDirection) -> [AudioRoute] {
        routes.filter { $0.direction == direction }.sorted {
            if $0.current != $1.current { return $0.current }
            return preferences.favorites.contains($0.candidate.id) && !preferences.favorites.contains($1.candidate.id)
        }
    }

    public func matches(_ direction: AudioDirection, query: String) -> [Candidate] {
        devices(direction).map(\.candidate).filter {
            query.isEmpty || $0.info.title.localizedStandardContains(query)
        }
    }

    public func contains(_ item: Candidate) -> Bool {
        guard case .text(let uid) = item.value else { return false }
        if item.info.id == "audio.applyProfile" {
            return links.contains { $0.id == uid && $0.candidate.id == item.id && $0.available(in: routes) }
        }
        return routes.contains { $0.uid == uid && $0.direction.actionID == item.info.id && $0.candidate.id == item.id }
    }

    private static func disconnected(_ title: String) -> Descriptor {
        Descriptor("audio.disconnected", title, "exclamationmark.triangle", input: .text,
            visible: false, allowsShortcut: true, group: "Audio")
    }

    public var actions: [Action] {
        var result = [Action(Self.disconnected("Disconnected device")) { _, _ in
            throw Failure.message("Audio device disconnected. Reconnect it or change the shortcut.")
        }]
        for direction in AudioDirection.allCases {
            let title = "Switch Audio " + direction.label
            let picker = Descriptor("audio.choose" + direction.label, title, direction.symbol,
                aliases: direction == .input ? ["microphone", "mic"] : ["speakers", "headphones"],
                group: "Audio", startsSection: direction == .output)
            result.append(Action(picker) { [self] _, context in
                await choose(direction, context)
                return .none
            })
            result.append(Action(direction.descriptor(title)) { [self] value, _ in
                guard case .text(let uid) = value else { throw Failure.invalid }
                try await select(output: direction == .output ? uid : nil, input: direction == .input ? uid : nil)
                return .none
            })
        }
        result.append(Action(Descriptor("audio.settings", "Show Audio Settings", "waveform", group: "Audio")) {
            [self] _, _ in
            await openSettings()
            return .none
        })
        result.append(Action(AudioLink.descriptor("Switch Linked Devices")) { [self] value, _ in
            guard case .text(let id) = value, let pair = await links.first(where: { $0.id == id })
            else { throw Failure.invalid }
            try await apply(pair)
            return .none
        })
        let toggle = Descriptor("audio.toggleInputMute", "Toggle Microphone Mute", "mic.slash",
            aliases: ["mute mic", "unmute mic", "audio"], group: "Audio")
        result.append(Action(toggle) { [self] _, _ in
            try await toggleInput()
            return .none
        })
        return result
    }

    public var profileMenu: [Candidate] {
        links.filter { $0.available(in: routes) }.map(\.candidate)
    }

    func toggleInput() async throws {
        guard microphone.mode == nil else { throw Failure.message("Stop the microphone hold mode first.") }
        defer { microphone.refresh() }
        try await perform { try await hardware.toggleInput() }
    }

    func select(output: String?, input: String?) async throws {
        try await apply(AudioLink(title: "", output: output, input: input))
    }

    func apply(_ profile: AudioLink) async throws {
        try await perform {
            let names = Dictionary(routes.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let result = try await hardware.apply(profile, levels: preferences.levels ?? [:], names: names) { [microphone] in
                microphone.interrupt("Switching audio devices.")
            }
            for route in result.routes { confirmed[route.direction] = route.uid }
            return result.message
        }
    }

    private func perform(_ operation: () async throws -> String) async throws {
        guard !busy else { throw Failure.message("An audio change is already in progress.") }
        busy = true
        defer {
            busy = false
            reload()
        }
        let result = try await operation()
        notice(result)
    }
}
