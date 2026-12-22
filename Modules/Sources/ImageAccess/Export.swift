import AppKit
import CommandAPI
import UniformTypeIdentifiers

public let savePNG = Action(
    Descriptor(
        "file.save", "Save as PNG", "square.and.arrow.down",
        input: .image, completion: "Image saved")
) { value, context in
    let frame = try Frame.read(value)
    let url = try await chooseDestination(context)
    try Task.checkCancellation()
    let data = try frame.pngData()
    try Task.checkCancellation()
    try data.write(to: url, options: .atomic)
    return .none
}

@MainActor private func chooseDestination(_ context: Invocation) async throws -> URL {
    let previous =
        NSWorkspace.shared.frontmostApplication
        ?? context.frontPID.flatMap { NSRunningApplication(processIdentifier: $0) }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    // The image editor and the thumbnail float, and would cover the panel.
    panel.level = .modalPanel
    panel.nameFieldStringValue = "Capeshift-\(Int(Date().timeIntervalSince1970)).png"
    defer {
        if let previous, previous.processIdentifier != getpid(), !previous.isTerminated,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        {
            previous.activate(options: [])
        }
    }
    try Task.checkCancellation()
    NSApp.activate()
    let response = await withTaskCancellationHandler {
        await panel.begin()
    } onCancel: {
        Task { @MainActor in panel.cancel(nil) }
    }
    guard response == .OK, let url = panel.url else { throw CancellationError() }
    return url
}
