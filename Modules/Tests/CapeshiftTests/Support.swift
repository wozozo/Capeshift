import AppKit
import XCTest

/// 600×400 px の空の画像
func makeBitmap() throws -> CGContext {
    try XCTUnwrap(
        CGContext(
            data: nil, width: 600, height: 400, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
}

/// 左上を原点として、画素の RGBA を返す。
func pixels(_ image: CGImage) throws -> (Int, Int) -> [UInt8] {
    let row = image.width * 4
    var bytes = [UInt8](repeating: 0, count: row * image.height)
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try XCTUnwrap(
            CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: row,
                space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return { x, y in Array(bytes[(y * row + x * 4)..<(y * row + x * 4 + 4)]) }
}

/// The lines of a response from OpenCode Go.
func lines(_ body: String) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream { stream in
        for line in body.split(separator: "\n") { stream.yield(String(line)) }
        stream.finish()
    }
}

func delta(_ text: String, _ finish: String = "null") -> String {
    #"data: {"choices":[{"finish_reason":\#(finish),"delta":{"content":"\#(text)","extra":[1]}}]}"# + "\n"
}
