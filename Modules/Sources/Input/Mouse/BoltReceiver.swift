import Foundation
import IOKit.hid

enum MouseError: LocalizedError {
    case unavailable, permission, timeout, conflict, invalid, disconnected, ambiguous, shiftReserved
    case sharedPointer, busy

    var retryable: Bool {
        switch self {
        case .unavailable, .disconnected, .timeout, .busy: true
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .unavailable: "Connect the MX Master 4 Bolt receiver and move the mouse."
        case .permission: "Allow Input Monitoring in System Settings, then reopen Capeshift."
        case .busy: "The mouse is busy. Retrying…"
        case .timeout: "No reply from the mouse. Move it and retry."
        case .conflict: "Another utility controls this mouse. Disable its mouse control and retry."
        case .shiftReserved:
            "The top button is still reserved. Quit other mouse utilities, then release the reservation."
        case .invalid: "The mouse returned an unsupported setting. No further changes were applied."
        case .disconnected: "The paired mouse changed or disconnected. Reconnect the original mouse."
        case .sharedPointer:
            "Pointer tuning needs a dedicated Bolt receiver. Use macOS pointer settings with a shared receiver."
        case .ambiguous: "Connect only one MX Master 4 and one Bolt receiver for setup."
        }
    }
}

extension Array where Element == UInt8 {
    func word(_ i: Int) -> Int { Int(self[i]) << 8 | Int(self[i + 1]) }
}

// Owned by a single worker thread. Only the vendor collection is opened, never a keyboard or mouse interface.
final class BoltReceiver {
    private(set) var pointer: PointerService?
    private let manager: IOHIDManager
    private let device: IOHIDDevice
    private let buffer: UnsafeMutablePointer<UInt8>
    private var requestSlot: UInt8 = 0
    private var request = [UInt8]()
    private var response: [UInt8]?
    private(set) var linkChanged = false
    private var software: UInt8 = 0
    private(set) var slot: UInt8 = 0
    private(set) var unit = [UInt8]()
    private var features = [Int: UInt8]()
    var notify: (Int, [UInt8]) -> Void = { _, _ in }

    init() throws {
        let manager = IOHIDManagerCreate(nil, 0)
        IOHIDManagerSetDeviceMatching(
            manager,
            ["VendorID": 0x046d, "ProductID": 0xc548, "PrimaryUsagePage": 0xff00] as CFDictionary)
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>,
            let device = devices.first
        else {
            throw MouseError.unavailable
        }
        guard devices.count == 1 else { throw MouseError.ambiguous }
        guard IOHIDDeviceOpen(device, 0) == kIOReturnSuccess else { throw MouseError.permission }
        buffer = .allocate(capacity: 64)
        self.manager = manager
        self.device = device
        IOHIDDeviceRegisterInputReportCallback(
            device, buffer, 64,
            { context, result, _, _, _, bytes, count in
                guard let context, result == kIOReturnSuccess, count == 20 || count == 7 else { return }
                let receiver = Unmanaged<BoltReceiver>.fromOpaque(context).takeUnretainedValue()
                receiver.receive(Array(UnsafeBufferPointer(start: bytes, count: count)))
            }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(
            device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    }

    deinit {
        IOHIDDeviceUnscheduleFromRunLoop(
            device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceClose(device, 0)
        buffer.deallocate()
    }

    private func receive(_ report: [UInt8]) {
        guard report[0] == (report.count == 20 ? 17 : 16) else { return }
        // A new link can reset volatile routing, even if it is back before the next health check.
        if !unit.isEmpty && Self.isLinkNotification(report, slot: slot) {
            linkChanged = true
            return
        }
        if report[1] == slot, report[3] == 0, report.count == 20,
            let feature = features.first(where: { $0.value == report[2] })
        {
            notify(feature.key, Array(report.dropFirst(4)))
        } else if report[1] == requestSlot,
            request.count == 2
                && (Array(report[2...3]) == request
                    || ((report[2] == 0xff || report[2] == 0x8f) && Array(report[3...4]) == request))
        {
            response = report
        }
    }

    static func isLinkNotification(_ report: [UInt8], slot: UInt8) -> Bool {
        guard report.count == 7 || report.count == 20 else { return false }
        return report[1] == slot && report[2] == 0x41 && report[3] == 0x10
    }

    static func featureResponse(_ reply: [UInt8], index: UInt8) throws -> [UInt8] {
        guard reply.count >= 7 else { throw MouseError.invalid }
        switch (reply[2], reply[5]) {
        case (0x8f, 8), (0x8f, 9): throw MouseError.disconnected
        case (0x8f, 7), (0xff, 8): throw MouseError.busy
        default:
            guard reply[2] == index, reply.count == 20 else { throw MouseError.invalid }
            return Array(reply.dropFirst(4))
        }
    }

    private func call(_ index: UInt8, _ function: UInt8, _ data: [UInt8] = []) throws -> [UInt8] {
        try Self.featureResponse(exchange(slot, index, function, data), index: index)
    }

    private func exchange(_ address: UInt8, _ index: UInt8, _ function: UInt8, _ data: [UInt8]) throws -> [UInt8] {
        guard !linkChanged else { throw MouseError.disconnected }
        software = software % 15 + 1
        requestSlot = address
        request = [index, address == 0xff ? function : function << 4 | software]
        defer { request = [] }
        response = nil
        let long = data.count > 3
        let report: [UInt8] =
            [long ? 17 : 16, address] + request + data
            + Array(repeating: 0, count: (long ? 16 : 3) - data.count)
        guard
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(report[0]), report, report.count)
                == kIOReturnSuccess
        else {
            throw MouseError.disconnected
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.65
        while !linkChanged && response == nil && ProcessInfo.processInfo.systemUptime < deadline {
            CFRunLoopRunInMode(.defaultMode, 0.02, true)
        }
        guard !linkChanged else { throw MouseError.disconnected }
        guard let response else { throw MouseError.timeout }
        return response
    }

    func openPointer() throws -> PointerService {
        if let pointer { return pointer }
        guard let location = IOHIDDeviceGetProperty(device, "LocationID" as CFString) as? Int else {
            throw MouseError.disconnected
        }
        let service = try PointerService(location: location)
        pointer = service
        return service
    }

    // Bolt receiver register B5 lists paired slots, including devices asleep during discovery.
    func verifyPointerOwner() throws {
        try verify()
        for i: UInt8 in 1...6 {
            let reply = try exchange(0xff, 0x83, 0xb5, [0x50 + i])
            try Self.checkSlot(reply, number: i, mouse: slot)
        }
    }

    static func checkSlot(_ reply: [UInt8], number: UInt8, mouse: UInt8) throws {
        guard reply.count >= 7 else { throw MouseError.invalid }
        if reply[2] == 0x8f {
            switch reply[5] {
            case 7: throw MouseError.busy
            case 8 where number != mouse: return
            case 8, 9: throw MouseError.disconnected
            default: throw MouseError.invalid
            }
        }
        guard reply.count == 20, reply[2] == 0x83, reply[3] == 0xb5, reply[4] == 0x50 + number else {
            throw MouseError.disconnected
        }
        guard number == mouse else { throw MouseError.sharedPointer }
        guard reply[5] & 15 == 2, reply.word(6) == 0x42b0 else { throw MouseError.disconnected }
    }

    private func index(_ id: Int) throws -> UInt8 {
        let value = try call(0, 0, [UInt8(id >> 8), UInt8(truncatingIfNeeded: id)])[0]
        guard value != 0 else { throw MouseError.invalid }
        return value
    }

    private func identity() throws -> [UInt8] {
        do { return try readIdentity() } catch MouseError.timeout { return try readIdentity() }
    }

    private func readIdentity() throws -> [UInt8] {
        let info = try call(index(3), 0)
        guard info.word(7) == 0xb042, info[1...4].contains(where: { $0 != 0 }) else {
            throw MouseError.disconnected
        }
        return Array(info[1...4])
    }

    func discover(bound: [UInt8]?, stopping: () -> Bool) throws {
        var matches = [(UInt8, [UInt8])]()
        for i: UInt8 in 1...6 {
            guard !stopping() else { throw CancellationError() }
            slot = i
            if let id = try? identity(), bound == nil || bound == id { matches.append((i, id)) }
        }
        guard let match = matches.first else { throw MouseError.unavailable }
        guard matches.count == 1 else { throw MouseError.ambiguous }
        (slot, unit) = match
        for id in [0x1b04, 0x2111, 0x2121, 0x2150, 0x2201] {
            guard !stopping() else { throw CancellationError() }
            features[id] = try index(id)
        }
        try verify()
    }

    func verify() throws {
        guard try identity() == unit else { throw MouseError.disconnected }
    }

    func read(_ feature: Int, _ function: UInt8, _ data: [UInt8] = []) throws -> [UInt8] {
        guard let index = features[feature] else { throw MouseError.invalid }
        do { return try call(index, function, data) } catch MouseError.timeout {
            return try call(index, function, data)
        }
    }

    func write(_ feature: Int, _ function: UInt8, _ data: [UInt8]) throws {
        try verify()
        guard try index(feature) == features[feature] else { throw MouseError.disconnected }
        guard let endpoint = features[feature] else { throw MouseError.invalid }
        // Never replay a write after losing its acknowledgement. The journal drives recovery.
        _ = try call(endpoint, function, data)
    }
}
