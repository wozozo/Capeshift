import CommandAPI
import Foundation

protocol AudioRouting: Actor {
    func inventory() throws -> [AudioRoute]
    func select(_ direction: AudioDirection, uid: String) async throws -> String
    func level(_ route: AudioRoute) throws -> Float
    func setLevel(_ value: Float, on route: AudioRoute) async throws
    func toggleInput() async throws -> String
}

extension AudioRouting {
    // For coarse controls require both readings to fit the same grid, with the new
    // value at the nearest step. A stable but unrelated change is not ours.
    private func rounded(_ value: Float, from previous: Float, target: Float) -> Bool {
        if abs(value - target) <= 0.0501 { return true }
        return (2...9).contains { count in
            let steps = Float(count)
            return abs((previous * steps).rounded() / steps - previous) < 0.001
                && abs((target * steps).rounded() / steps - value) < 0.001
        }
    }

    private func verifiedLevel(_ route: AudioRoute, target: Float, previous: Float) async throws -> Float {
        var last: Float?
        for attempt in 0...20 {
            let value = try level(route)
            if abs(value - target) < 0.001 { return value }
            if value == last, value != previous || attempt == 20, rounded(value, from: previous, target: target) { return value }
            last = value
            if attempt < 20 { try await Task.sleep(for: .milliseconds(25)) }
        }
        throw Failure.message("Couldn’t verify volume for " + route.name + ".")
    }

    @discardableResult
    func apply(_ profile: AudioLink, levels: [String: Int], names: [String: String] = [:],
        beforeSwitch: @MainActor @Sendable () -> Void = {}) async throws -> (message: String, routes: [AudioRoute]) {
        let devices = try inventory()
        guard profile.available(in: devices) else { throw Failure.message("Connect the selected devices first.") }
        let previous = devices.filter(\.current)
        var targets = [AudioRoute]()
        var changes = [(device: AudioRoute, old: Float, new: Float)]()
        for direction in AudioDirection.allCases {
            let uid = direction == .output ? profile.output : profile.input
            guard let uid, let route = devices.first(where: { $0.direction == direction && $0.uid == uid }) else { continue }
            targets.append(route)
            let override = direction == .output ? profile.outputLevel : profile.inputLevel
            guard let percent = override ?? levels[route.candidate.id] else { continue }
            guard route.supportsVolume == true, (0...100).contains(percent) else {
                throw Failure.message("Can’t set the saved volume for " + route.name + ".")
            }
            changes.append((route, try level(route), Float(percent) / 100))
        }

        var attempted = [AudioRoute]()
        var written = [(device: AudioRoute, old: Float, target: Float, observed: Float?)]()
        try Task.checkCancellation()
        if targets.contains(where: { !$0.current }) { await beforeSwitch() }
        do {
            for route in targets {
                try Task.checkCancellation()
                attempted.append(route)
                _ = try await select(route.direction, uid: route.uid)
            }
            func check() throws {
                let defaults = try self.inventory().filter(\.current)
                for route in targets where !defaults.contains(where: { $0.direction == route.direction && $0.uid == route.uid }) {
                    throw Failure.message("The selected devices changed while switching.")
                }
            }
            try check()
            for change in changes {
                try Task.checkCancellation()
                try check()
                written.append((change.device, change.old, change.new, nil))
                try await setLevel(change.new, on: change.device)
                let actual = try await verifiedLevel(change.device, target: change.new, previous: change.old)
                written[written.count - 1].observed = actual
            }
            try check()
            let linked = try inventory().filter { device in
                device.current && !targets.contains { $0.direction == device.direction }
                    && !previous.contains { $0.id == device.id }
            }
            let reported = targets + linked
            let message = reported.map { route in
                let value = written.first(where: { $0.device.direction == route.direction })?.observed
                return route.direction.label + " · " + (names[route.id] ?? route.name) + (value.map { " · " + String(Int(($0 * 100).rounded())) + "%" } ?? "")
            }.joined(separator: "   ")
            return (message, reported)
        } catch {
            var unrestored = [String]()
            for change in written.reversed() {
                do {
                    if try level(change.device) == change.old { continue }
                    let observed: Float
                    if let value = change.observed { observed = value }
                    else {
                        // A driver may throw after changing the volume, e.g. while restoring mute.
                        observed = try await verifiedLevel(change.device, target: change.target, previous: change.old)
                    }
                    let actual = try level(change.device)
                    if actual == change.old { continue }
                    guard actual == observed else { throw Failure.invalid }
                    try await setLevel(change.old, on: change.device)
                    _ = try await verifiedLevel(change.device, target: change.old, previous: actual)
                } catch { unrestored.append(change.device.name) }
            }
            for target in attempted.reversed() {
                guard let old = previous.first(where: { $0.direction == target.direction }), old.uid != target.uid,
                    let current = try? inventory().first(where: { $0.direction == target.direction && $0.current }),
                    current.uid == target.uid else { continue }
                _ = try? await select(old.direction, uid: old.uid)
            }
            let actual = (try? inventory().filter(\.current).map { $0.direction.label + " · " + $0.name }) ?? []
            let warning = unrestored.isEmpty ? "" : "Check volume for " + unrestored.joined(separator: ", ")
            throw Failure.message(([error.localizedDescription, warning] + actual).filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }
}
