import CommandAPI
import ImageAccess
import Vision

public let recognize = Action(
    Descriptor(
        "vision.readText", "Recognize Text", "text.viewfinder",
        input: .image, output: .text, visible: false)
) { value, _ in
    let image = try Frame.read(value)
    let request = VNRecognizeTextRequest()
    request.recognitionLanguages = ["ja-JP", "en-US"]
    request.recognitionLevel = .accurate
    try await withTaskCancellationHandler {
        try Task.checkCancellation()
        do {
            try VNImageRequestHandler(cgImage: image.pixels).perform([request])
        } catch {
            try Task.checkCancellation()
            throw error
        }
    } onCancel: {
        request.cancel()
    }
    try Task.checkCancellation()
    let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    guard !text.isEmpty else { throw Failure.message("No text found. Try selecting a different area.") }
    return .text(text)
}
