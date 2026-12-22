import AudioToolbox
import CommandAPI
import CoreAudio

/// The default output device.
struct AudioOutput {
    private static let noVolume = Failure.message("This output device has no volume control.")
    private static let noMute = Failure.message("This output device has no mute control.")
    private let device: AudioDeviceID

    init() throws {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
            id != kAudioObjectUnknown
        else { throw Failure.message("No sound output device.") }
        device = id
    }

    func volume() throws -> Float { try read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, 0) }

    func setVolume(_ value: Float) throws {
        try write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, value)
    }

    func muted() throws -> Bool { try read(kAudioDevicePropertyMute, UInt32(0)) != 0 }

    func setMuted(_ value: Bool) throws { try write(kAudioDevicePropertyMute, UInt32(value ? 1 : 0)) }

    private static func address(
        _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private func read<T>(_ selector: AudioObjectPropertySelector, _ initial: T) throws -> T {
        var address = Self.address(selector, kAudioDevicePropertyScopeOutput)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(device, &address),
            withUnsafeMutablePointer(
                to: &value, { AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0) }) == noErr
        else { throw selector == kAudioDevicePropertyMute ? Self.noMute : Self.noVolume }
        return value
    }

    private func write<T>(_ selector: AudioObjectPropertySelector, _ value: T) throws {
        var address = Self.address(selector, kAudioDevicePropertyScopeOutput)
        var settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(device, &address),
            AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue,
            withUnsafePointer(
                to: value,
                { AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) }) == noErr
        else { throw selector == kAudioDevicePropertyMute ? Self.noMute : Self.noVolume }
    }
}
