import AudioToolbox
import CommandAPI
import CoreAudio

struct AudioControl {
    private var noVolume: Failure { .message("This " + direction.rawValue + " device has no volume control.") }
    private let direction: AudioDirection
    private var noMute: Failure { .message("This " + direction.label.lowercased() + " device has no mute control.") }
    let device: AudioDeviceID

    init(device: AudioDeviceID, direction: AudioDirection) {
        self.device = device
        self.direction = direction
    }

    private func writable(_ selector: UInt32) -> Bool {
        var address = Self.address(selector, direction.scope)
        var flag = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &flag) == noErr && flag.boolValue
    }

    var supportsVolume: Bool { writable(kAudioHardwareServiceDeviceProperty_VirtualMainVolume) }
    var supportsMute: Bool { writable(kAudioDevicePropertyMute) }

    init(_ direction: AudioDirection = .output) throws {
        self.direction = direction
        var address = Self.address(direction.selector, kAudioObjectPropertyScopeGlobal)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
            id != kAudioObjectUnknown
        else { throw Failure.message("No sound " + direction.label.lowercased() + " device.") }
        device = id
    }

    func volume() throws -> Float { try read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, 0) }

    func setVolume(_ value: Float) throws {
        try write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, value)
    }

    func muted() throws -> Bool { try read(kAudioDevicePropertyMute, UInt32(0)) != 0 }

    func setMuted(_ value: Bool) throws { try write(kAudioDevicePropertyMute, UInt32(value ? 1 : 0)) }

    static func address(
        _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private func read<T>(_ selector: AudioObjectPropertySelector, _ initial: T) throws -> T {
        var address = Self.address(selector, direction.scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(device, &address),
            withUnsafeMutablePointer(
                to: &value, { AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0) }) == noErr
        else { throw selector == kAudioDevicePropertyMute ? noMute : noVolume }
        return value
    }

    private func write<T>(_ selector: AudioObjectPropertySelector, _ value: T) throws {
        var address = Self.address(selector, direction.scope)
        guard writable(selector),
            withUnsafePointer(
                to: value,
                { AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) }) == noErr
        else { throw selector == kAudioDevicePropertyMute ? noMute : noVolume }
    }
}
