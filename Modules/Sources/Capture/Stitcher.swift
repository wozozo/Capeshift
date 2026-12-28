import CommandAPI
import CoreGraphics

/// Joins captures of an area that scrolls down into one image.
struct Stitcher: Sendable {
    enum Step: Sendable, Equatable { case added, unchanged, lost, full }

    private let trailing: Int
    private let limit: Int
    private var strips: [CGImage] = []
    /// The rows of the last capture that added something.
    private var last: Rows?
    private(set) var height = 0

    /// Leaves out `trailing` pixels on the right when comparing, since a scroll bar shows there only while scrolling.
    init(ignoring trailing: Int, limit: Int = 30_000) {
        self.trailing = trailing
        self.limit = limit
    }

    /// Adds what `image` shows below the last capture. Adds nothing unless the position is certain.
    mutating func add(_ image: CGImage) throws -> Step {
        guard height < limit else { return .full }
        let rows = try Rows(image, ignoring: trailing)
        var new = rows.count
        if let last {
            guard image.width == strips[0].width, rows.count == last.count else { throw Failure.invalid }
            guard let distance = rows.distance(from: last) else { return .lost }
            guard distance > 0 else { return .unchanged }
            new = distance
        }
        let kept = min(new, limit - height)
        strips.append(
            try copied(image, CGRect(x: 0, y: image.height - new, width: image.width, height: kept)))
        height += kept
        last = rows
        return height == limit ? .full : .added
    }

    func image() throws -> CGImage {
        guard let width = strips.first?.width else { throw Failure.invalid }
        let bitmap = try canvas(width: width, height: height)
        var bottom = height
        for strip in strips {
            bottom -= strip.height
            bitmap.draw(strip, in: CGRect(x: 0, y: bottom, width: width, height: strip.height))
        }
        guard let result = bitmap.makeImage() else { throw Failure.invalid }
        return result
    }
}

/// The brightness of each row of pixels, averaged over groups of 16.
private struct Rows: Sendable {
    /// Smaller differences in brightness count as equal.
    private static let tolerance = 8
    let count: Int
    private let width: Int
    private let values: [UInt8]
    /// Whether each row shows more than a plain color.
    private let patterned: [Bool]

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

    /// How far the content moved up since `old`, negative if it moved down, or nil if that isn’t certain.
    func distance(from old: Rows) -> Int? {
        values.withUnsafeBufferPointer { new in
            old.values.withUnsafeBufferPointer { previous in
                func differ(_ a: Int, _ b: Int) -> Bool {
                    for x in 0..<width where abs(Int(previous[a * width + x]) - Int(new[b * width + x])) > Self.tolerance {
                        return true
                    }
                    return false
                }
                // Rows that stay at the top belong to a fixed header.
                guard let top = (0..<count).first(where: { differ($0, $0) }) else { return 0 }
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
                return best.distance
            }
        }
    }
}
