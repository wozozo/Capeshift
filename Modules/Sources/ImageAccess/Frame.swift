import AppKit
import CommandAPI

public final class Frame: ImageReference {
    public let pixels: CGImage
    public let pointSize: CGSize

    public init(_ pixels: CGImage, scale: CGFloat = 1) {
        self.pixels = pixels
        pointSize = CGSize(width: CGFloat(pixels.width) / scale, height: CGFloat(pixels.height) / scale)
    }

    public func pngData() throws -> Data {
        let rep = NSBitmapImageRep(cgImage: pixels)
        rep.size = pointSize
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw Failure.message("Couldn’t convert the image to PNG.")
        }
        return data
    }

    public static func read(_ value: Value) throws -> Frame {
        guard case .image(let ref) = value, let frame = ref as? Frame else { throw Failure.invalid }
        return frame
    }

    public var preview: NSImage { NSImage(cgImage: pixels, size: pointSize) }
}
