import AppKit
import Carbon
import CommandAPI
import IOKit.hidsystem

@MainActor public final class SystemCommands {
    /// Shows a short result, such as the new volume.
    public var notice: (String) -> Void = { _ in }

    public init() {}

    public var actions: [Action] {
        SystemCommand.allCases.map { command in
            Action(command.info) { [self] _, context in
                try await run(command, front: context.frontPID)
                return .none
            }
        }
    }

    private func run(_ command: SystemCommand, front: Int32?) async throws {
        switch command {
        case .missionControl:
            _ = try await NSWorkspace.shared.openApplication(
                at: URL(filePath: "/System/Applications/Mission Control.app"), configuration: .init())
        case .appearance:
            try await script(
                "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
        case .sleep: try await execute("/usr/bin/pmset", ["sleepnow"])
        case .sleepDisplays: try await execute("/usr/bin/pmset", ["displaysleepnow"])
        case .screenSaver:
            _ = try await NSWorkspace.shared.openApplication(
                at: URL(filePath: "/System/Library/CoreServices/ScreenSaverEngine.app"), configuration: .init())
        case .lock: try lock()
        case .restart:
            try await script("tell application \"System Events\" to restart with state saving preference")
        case .shutDown:
            try await script("tell application \"System Events\" to shut down with state saving preference")
        case .logOut: try await script("tell application \"System Events\" to log out")
        case .mute: try toggleMute()
        case .volumeUp: try stepVolume(1)
        case .volumeDown: try stepVolume(-1)
        case .volume0: try setVolume(0)
        case .volume25: try setVolume(0.25)
        case .volume50: try setVolume(0.5)
        case .volume75: try setVolume(0.75)
        case .volume100: try setVolume(1)
        case .playPause: try pressMediaKey(NX_KEYTYPE_PLAY)
        case .nextTrack: try pressMediaKey(NX_KEYTYPE_NEXT)
        case .previousTrack: try pressMediaKey(NX_KEYTYPE_PREVIOUS)
        case .openTrash:
            NSWorkspace.shared.open(try FileManager.default.url(
                for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
        case .emptyTrash:
            // AppleScript otherwise gives up after two minutes.
            try await script("""
                with timeout of 3600 seconds
                    tell application "Finder" to if (count of items of trash) > 0 then empty trash
                end timeout
                """)
        case .ejectDisks: try await ejectDisks()
        case .hideOthers:
            let front = try requireFront(front)
            // Capeshift counts as a regular app while its settings are open.
            for app in apps
            where app.activationPolicy == .regular && app.processIdentifier != front && app != .current { app.hide() }
        case .showHidden: for app in apps where app.isHidden { app.unhide() }
        case .quitAll: quitApps(keeping: nil)
        case .quitOthers: quitApps(keeping: try requireFront(front))
        case .restartFrontmost: try await restart(try requireFront(front))
        }
    }

    // MARK: Apps

    private var apps: [NSRunningApplication] { NSWorkspace.shared.runningApplications }

    private func requireFront(_ pid: Int32?) throws -> Int32 {
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier else {
            throw Failure.message("No app in front.")
        }
        return pid
    }

    private func quitApps(keeping front: Int32?) {
        let running = apps
        let targets = Set(quitTargets(
            running.map {
                RunningApp(
                    pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, regular: $0.activationPolicy == .regular)
            }, own: ProcessInfo.processInfo.processIdentifier, keeping: front))
        for app in running where targets.contains(app.processIdentifier) { app.terminate() }
    }

    private func restart(_ pid: Int32) async throws {
        guard let app = NSRunningApplication(processIdentifier: pid), let url = app.bundleURL else {
            throw Failure.message("No app in front.")
        }
        let name = app.localizedName ?? url.deletingPathExtension().lastPathComponent
        app.terminate()
        for _ in 0..<100 where !app.isTerminated { try await Task.sleep(for: .milliseconds(100)) }
        guard app.isTerminated else {
            throw Failure.message("\(name) didn’t quit, so it wasn’t restarted.")
        }
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    // MARK: Disks

    private func ejectDisks() async throws {
        let failed = try await Task.detached {
            let targets = mountedDisks()
            guard !targets.isEmpty else { throw Failure.message("No disks to eject.") }
            return targets.filter { url in
                // Ejecting one volume also removes the others on the same disk.
                guard mountedDisks().contains(url) else { return false }
                do {
                    try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                    return false
                } catch { return true }
            }.map { FileManager.default.displayName(atPath: $0.path) }
        }.value
        if !failed.isEmpty { throw Failure.message("Couldn’t eject \(failed.joined(separator: ", ")).") }
    }

    // MARK: Sound

    private func toggleMute() throws {
        let output = try AudioControl()
        let muted = try !output.muted()
        try output.setMuted(muted)
        notice(muted ? "Muted" : "Unmuted")
    }

    private func stepVolume(_ steps: Int) throws {
        try setVolume(steppedVolume(AudioControl().volume(), by: steps), unmute: steps > 0)
    }

    private func setVolume(_ value: Float) throws { try setVolume(value, unmute: value > 0) }

    private func setVolume(_ value: Float, unmute: Bool) throws {
        let output = try AudioControl()
        try output.setVolume(value)
        // Some devices have a volume but no mute control.
        if unmute, (try? output.muted()) == true { try output.setMuted(false) }
        notice("Volume \(Int((value * 100).rounded()))%")
    }

    // MARK: Keys

    private func lock() throws {
        guard AXIsProcessTrusted() else { throw Failure.accessibility }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: down)
            event?.flags = [.maskControl, .maskCommand]
            event?.post(tap: .cghidEventTap)
        }
    }

    private func pressMediaKey(_ key: Int32) throws {
        guard AXIsProcessTrusted() else { throw Failure.accessibility }
        for state in [NX_KEYDOWN, NX_KEYUP] {
            NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(state) << 8),
                timestamp: 0, windowNumber: 0, context: nil, subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),
                data1: Int(key) << 16 | Int(state) << 8, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Processes

    private func script(_ source: String) async throws {
        try await execute("/usr/bin/osascript", ["-e", source])
    }

    private func execute(_ path: String, _ arguments: [String]) async throws {
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { process in
                guard process.terminationStatus != 0 else { return done.resume() }
                let output = errors.fileHandleForReading.readDataToEndOfFile()
                done.resume(throwing: scriptError(String(decoding: output, as: UTF8.self)))
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(throwing: error)
            }
        }
    }
}

private func mountedDisks() -> [URL] {
    let keys: Set<URLResourceKey> = [
        .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsLocalKey,
    ]
    let volumes = FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? []
    return volumes.filter { url in
        guard url.path != "/", let values = try? url.resourceValues(forKeys: keys) else { return false }
        return isEjectable(
            internal: values.volumeIsInternal,
            removable: values.volumeIsRemovable == true || values.volumeIsEjectable == true,
            local: values.volumeIsLocal)
    }
}
