import AppKit
import CommandAPI
import ImageAccess

@MainActor public var clipboardRevision: Int { NSPasteboard.general.changeCount }

@MainActor func copy(
    _ item: NSPasteboardWriting, expected: Int? = nil, options: NSPasteboard.ContentsOptions = [],
    to board: NSPasteboard = .general
) throws {
    try Task.checkCancellation()
    if let expected, board.changeCount != expected {
        throw Failure.message("Clipboard changed. Your newer copy was kept.")
    }
    board.prepareForNewContents(with: options)
    guard board.writeObjects([item]) else { throw Failure.message("Couldn’t copy to the clipboard.") }
}

public let writeText = Action(
    Descriptor(
        "clipboard.writeText", "Copy Text", "doc.on.doc",
        input: .text, visible: false)
) { value, context in
    guard case .text(let text) = value else { throw Failure.invalid }
    try await copy(text as NSString, expected: context.clipboardChangeCount)
    return .none
}

public let writeImage = Action(
    Descriptor(
        "clipboard.writeImage", "Copy Image", "doc.on.doc",
        input: .image, completion: "Image copied")
) { value, _ in
    let frame = try Frame.read(value)
    try await MainActor.run { try copy(frame.preview) }
    return .none
}
