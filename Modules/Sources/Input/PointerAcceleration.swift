import Foundation
import IOKit

struct PointerTuning: Codable, Equatable {
    enum Mode: String, Codable { case adjusted, custom }

    var mode: Mode = .adjusted
    var sensitivity = 1.0
    var acceleration = 0.4

    var valid: Bool { (0.5...4).contains(sensitivity) && (0...3).contains(acceleration) }

    // HID values are 16.16 fixed point. This resolution normalizes motion before acceleration.
    var resolution: Int { Int((400 * 65536 / sensitivity).rounded()) }
    var index: Int { Int((acceleration * 65536).rounded()) }
    var curve: Int { mode == .custom ? Int((acceleration * 100).rounded()) : -1 }

    // macOS squares the parabolic coefficient. Below the knee y = x + strength * x² / 8.
    // Above it, the tangent bounds the gain even on a very fast flick.
    static func coefficients(_ strength: Int) -> [String: Int] {
        [
            "HIDAccelIndex": 0, "HIDAccelGainLinear": 65536,
            "HIDAccelGainParabolic": Int((sqrt(Double(strength) / 800) * 65536).rounded()),
            "HIDAccelTangentSpeedLinear": 8 * 65536,
        ]
    }

    static func strength(_ curves: [[String: Int]]) throws -> Int {
        guard let curve = curves.first else { return -1 }
        guard curves.count == 1, let gain = curve["HIDAccelGainParabolic"], (0...65536).contains(gain) else {
            throw MouseError.conflict
        }
        let n = Int((pow(Double(gain) / 65536, 2) * 800).rounded())
        guard n <= 300, coefficients(n) == curve else { throw MouseError.conflict }
        return n
    }
}

// The receiver exposes one mouse event service for all slots. Never write global defaults.
final class PointerService {
    private let service: io_service_t
    private let matching: String
    let id: UInt64
    private static let curvesKey = "UserPointerAccelCurvesKey"

    init(location: Int) throws {
        guard location > 0 else { throw MouseError.disconnected }
        let properties = [
            "VendorID": 0x046d, "ProductID": 0xc548, "LocationID": location,
            "PrimaryUsagePage": 1, "PrimaryUsage": 2,
        ]
        let query = ["IOProviderClass": "AppleUserHIDEventService", "IOPropertyMatch": properties] as CFDictionary
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(0, query, &iterator) == KERN_SUCCESS else { throw MouseError.disconnected }
        defer { IOObjectRelease(iterator) }
        let first = IOIteratorNext(iterator)
        guard first != 0 else { throw MouseError.disconnected }
        let other = IOIteratorNext(iterator)
        if other != 0 {
            IOObjectRelease(other)
            IOObjectRelease(first)
            throw MouseError.ambiguous
        }
        var registryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(first, &registryID) == KERN_SUCCESS else {
            IOObjectRelease(first)
            throw MouseError.disconnected
        }
        service = first
        id = registryID
        matching = String(decoding: try JSONEncoder().encode(properties), as: UTF8.self)
    }

    deinit { IOObjectRelease(service) }

    private func properties() throws -> [String: Any] {
        guard
            let values = IORegistryEntryCreateCFProperty(
                service, "HIDEventServiceProperties" as CFString, nil, 0
            )?.takeRetainedValue() as? [String: Any]
        else { throw MouseError.disconnected }
        return values
    }

    func value(_ field: MouseField) throws -> Int {
        let values = try properties()
        switch field {
        case .resolution:
            if let value = values["HIDPointerResolution"] as? Int { return value }
            if let value = IORegistryEntryCreateCFProperty(
                service, "HIDPointerResolution" as CFString, nil, 0
            )?.takeRetainedValue() as? Int {
                return value
            }
        case .acceleration:
            if let value = values["HIDMouseAcceleration"] as? NSNumber { return Int(value.int32Value) }
        case .linear:
            return (values["HIDUseLinearScalingMouseAcceleration"] as? NSNumber)?.intValue ?? 0
        case .curve:
            guard let raw = values[Self.curvesKey] else { return -1 }
            guard let curves = raw as? [[String: Int]] else { throw MouseError.conflict }
            return try PointerTuning.strength(curves)
        default: break
        }
        throw MouseError.invalid
    }

    func apply(_ field: MouseField, _ number: Int) throws {
        guard field.accepts(number) else { throw MouseError.invalid }
        let acceleration = try value(.acceleration)
        var refresh = ["HIDMouseAcceleration": acceleration]
        switch field {
        case .acceleration: refresh["HIDMouseAcceleration"] = number
        case .linear: refresh = ["HIDUseLinearScalingMouseAcceleration": number]
        case .resolution:
            try set("HIDPointerResolution", NSNumber(value: number))
        case .curve:
            let curves = number < 0 ? [] : [PointerTuning.coefficients(number)]
            try set(Self.curvesKey, curves as CFArray)
        default: throw MouseError.invalid
        }

        // Registry writes alone don't reload the live pointer filter. Ask the matching service to rebuild it.
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/hidutil")
        let json = String(decoding: try JSONEncoder().encode(refresh), as: UTF8.self)
        process.arguments = ["property", "--matching", matching, "--set", json]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw MouseError.permission }
    }

    private func set(_ key: String, _ value: CFTypeRef) throws {
        guard IORegistryEntrySetCFProperty(service, key as CFString, value) == KERN_SUCCESS else {
            throw MouseError.permission
        }
    }
}
