import CommandAPI
import CoreGraphics
import Foundation

/// Joins captures of an area that scrolls down into one image.
struct Stitcher: Sendable {
    enum Step: Sendable, Equatable { case added, unchanged, lost, full }

    private let trailing: Int
    private let limit: Int
    private var width = 0
    /// Four bytes per pixel, from the top.
    private var pixels: [UInt8] = []
    /// Whether each row of the result shows more than a plain color.
    private var patterned: [Bool] = []
    /// The last capture whose position is known, and that position.
    private var last: (rows: Rows, offset: Int)?
    var height: Int { patterned.count }

    /// Leaves out `trailing` pixels on the right when comparing, since a scroll bar shows there only while scrolling.
    init(ignoring trailing: Int, limit: Int = 30_000) {
        self.trailing = trailing
        self.limit = limit
    }

    /// Adds what `image` shows below the result, and updates the rows it shows again, since content may load late.
    /// Changes nothing unless the position is certain.
    mutating func add(_ image: CGImage) throws -> Step {
        guard height < limit else { return .full }
        let rows = try Rows(image, ignoring: trailing)
        var offset = 0
        var header = 0
        if let last {
            guard image.width == width, rows.count == last.rows.count else { throw Failure.invalid }
            guard let move = rows.move(from: last.rows) else { return .lost }
            guard move.distance != 0 else { return .unchanged }
            offset = last.offset + move.distance
            header = move.header
        }
        let bytes = try rgba(image)
        let before = height
        width = image.width
        last = (rows, offset)
        let bottom = offset + rows.count
        let end = min(bottom, limit)
        if end > before {
            pixels.append(contentsOf: repeatElement(0, count: (end - before) * width * 4))
            patterned.append(contentsOf: repeatElement(false, count: end - before))
        }
        // The first capture keeps its header, and later ones leave theirs out.
        let start = max(header, offset + header)
        if start < end {
            for row in start..<end {
                // Rows shown before keep their right side, or every position of the scroll bar would stay in the image.
                let length = (row < before ? max(0, width - trailing) : width) * 4
                let source = (row - offset) * width * 4
                pixels.replaceSubrange(row * width * 4..<row * width * 4 + length, with: bytes[source..<source + length])
            }
            patterned.replaceSubrange(start..<end, with: rows.patterned[(start - offset)..<(end - offset)])
        }
        // Scrolling past the end shows plain rows until the content springs back.
        let shown = max(bottom, rows.count)
        if shown < height, !patterned[shown...].contains(true) {
            patterned.removeSubrange(shown...)
            pixels.removeSubrange((shown * width * 4)...)
        }
        return height == limit ? .full : height > before ? .added : .unchanged
    }

    /// The result so far, made smaller to fit `size`.
    func preview(fitting size: CGSize) throws -> CGImage {
        guard height > 0 else { throw Failure.invalid }
        let ratio = min(1, size.width / CGFloat(width), size.height / CGFloat(height))
        let small = CGSize(
            width: max(1, (CGFloat(width) * ratio).rounded()), height: max(1, (CGFloat(height) * ratio).rounded()))
        // Reads the pixels in place, since copying a tall image each time would slow the capture down.
        return try pixels.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress,
                let provider = CGDataProvider(
                    dataInfo: nil, data: base, size: buffer.count, releaseData: { _, _, _ in }),
                let context = CGContext(
                    data: nil, width: Int(small.width), height: Int(small.height), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Failure.invalid }
            context.interpolationQuality = .medium
            context.draw(try image(from: provider), in: CGRect(origin: .zero, size: small))
            guard let result = context.makeImage() else { throw Failure.invalid }
            return result
        }
    }

    func image() throws -> CGImage {
        guard height > 0, let provider = CGDataProvider(data: Data(pixels) as CFData) else { throw Failure.invalid }
        return try image(from: provider)
    }

    private func image(from provider: CGDataProvider) throws -> CGImage {
        guard
            let result = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw Failure.invalid }
        return result
    }
}

private func rgba(_ image: CGImage) throws -> [UInt8] {
    let row = image.width * 4
    var bytes = [UInt8](repeating: 0, count: row * image.height)
    try bytes.withUnsafeMutableBytes { buffer in
        guard
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.invalid }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}

/// The brightness of each row of pixels, averaged over groups of 16.
private struct Rows: Sendable {
    /// Smaller differences in brightness count as equal.
    private static let tolerance = 8
    let count: Int
    private let width: Int
    private let values: [UInt8]
    /// Whether each row shows more than a plain color.
    let patterned: [Bool]

    init(_ image: CGImage, ignoring trailing: Int) throws {
        let compared = max(1, image.width - trailing)
        let width = max(1, compared / 16)
        let count = image.height
        // Cropping first keeps the ignored pixels from blending into the last group.
        guard let part = image.cropping(to: CGRect(x: 0, y: 0, width: compared, height: count)) else {
            throw Failure.invalid
        }
        var values = [UInt8](repeating: 0, count: width * count)
        try values.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: count, bitsPerComponent: 8, bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { throw Failure.invalid }
            context.interpolationQuality = .medium
            context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: count))
        }
        self.width = width
        self.count = count
        self.values = values
        patterned = (0..<count).map { row in
            let line = values[(row * width)..<((row + 1) * width)]
            return Int(line.max()!) - Int(line.min()!) > Self.tolerance
        }
    }

    /// How far the content moved up since `old`, negative if it moved down, and how many rows at the top stayed.
    /// Returns nil if that isn’t certain.
    func move(from old: Rows) -> (distance: Int, header: Int)? {
        values.withUnsafeBufferPointer { new in
            old.values.withUnsafeBufferPointer { previous in
                func differ(_ a: Int, _ b: Int) -> Bool {
                    for x in 0..<width where abs(Int(previous[a * width + x]) - Int(new[b * width + x])) > Self.tolerance {
                        return true
                    }
                    return false
                }
                // Rows that stay at the top belong to a fixed header.
                guard let top = (0..<count).first(where: { differ($0, $0) }) else { return (0, count) }
                let reach = count - top - count / 10
                guard reach > 0 else { return nil }
                /// The share of rows with content that differ, or nil if too few have content to prove anything.
                func cost(_ distance: Int, step: Int) -> Double? {
                    var different = 0
                    var compared = 0
                    for row in stride(from: max(top, top - distance), to: min(count, count - distance), by: step) {
                        if differ(row + distance, row) {
                            different += 1
                            compared += 1
                        } else if patterned[row] || old.patterned[row + distance] {
                            compared += 1
                        }
                    }
                    return compared * step >= 40 ? Double(different) / Double(compared) : nil
                }
                func costs(_ range: ClosedRange<Int>, step: Int) -> [(distance: Int, cost: Double)] {
                    range.filter { $0 != 0 }.compactMap { distance in cost(distance, step: step).map { (distance, $0) } }
                }
                let rough = costs(-reach...reach, step: 2)
                guard let near = rough.min(by: { $0.cost < $1.cost })?.distance else { return nil }
                // Every other row can miss an edge that is off by one, so compare all rows around the best match.
                let fine = costs(max(-reach, near - 8)...min(reach, near + 8), step: 1)
                guard let best = fine.min(by: { $0.cost < $1.cost }), best.cost <= 0.03,
                    fine.allSatisfy({ $0.distance == best.distance || $0.cost > best.cost }),
                    rough.allSatisfy({ abs($0.distance - near) <= 8 || $0.cost >= best.cost + 0.2 })
                else { return nil }
                return (best.distance, top)
            }
        }
    }
}
