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
    /// The brightness of the rows of the result.
    private var rows = Rows()
    /// The last capture whose position is known, and that position.
    private var last: (rows: Rows, offset: Int)?
    var height: Int { rows.count }

    /// Leaves out `trailing` pixels on the right when comparing, since a scroll bar shows there only while scrolling.
    init(ignoring trailing: Int, limit: Int = 30_000) {
        self.trailing = trailing
        self.limit = limit
    }

    /// Adds what `image` shows below the result, and updates the rows it shows again, since content may load late.
    /// Changes nothing unless the position is certain.
    mutating func add(_ image: CGImage) throws -> Step {
        guard height < limit else { return .full }
        let new = try Rows(image, ignoring: trailing)
        var offset = 0
        var header = 0
        if let last {
            guard image.width == width, new.count == last.rows.count else { throw Failure.invalid }
            guard let distance = new.distance(from: last.rows) else { return .lost }
            guard distance != 0 else { return .unchanged }
            offset = last.offset + distance
            // Rows that stay at the top while the rest moves.
            header = (0..<new.count).first { new.differs(at: $0, from: last.rows, at: $0) } ?? 0
        }
        let bytes = try rgba(image)
        let before = height
        let down = offset > last?.offset ?? 0
        width = image.width
        last = (new, offset)
        let end = min(offset + new.count, limit)
        if end > before {
            pixels.append(contentsOf: repeatElement(0, count: (end - before) * width * 4))
            rows.grow(to: end, like: new)
        }
        // Nothing overlaps the result once the user is more than a screen above its top.
        for row in min(max(0, -offset), end - offset)..<(end - offset) {
            let target = offset + row
            var length = width
            if target < before {
                guard rows.differs(at: target, from: new, at: row) else { continue }
                // Bars that stay in place cover the edges of a capture. What they covered shows once it has moved
                // further in, so the end of the result takes the new rows, and the rest keeps its rows at the edges.
                let quarter = new.count / 4
                let covered = down && target >= before - quarter
                guard row >= max(header, covered ? new.count / 10 : quarter), covered || row < new.count - quarter else { continue }
                // Otherwise every position of the scroll bar would stay in the image.
                if !covered { length = max(0, width - trailing) }
            }
            let source = row * width * 4
            pixels.replaceSubrange(
                target * width * 4..<(target * width + length) * 4, with: bytes[source..<source + length * 4])
            rows.copy(row, of: new, to: target)
        }
        // Scrolling past the end shows plain rows until the content springs back.
        let shown = max(offset + new.count, new.count)
        if shown < height, !(shown..<height).contains(where: rows.isPatterned) {
            rows.shrink(to: shown)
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
    private(set) var count = 0
    private var width = 0
    private var values: [UInt8] = []

    /// No rows yet.
    init() {}

    init(_ image: CGImage, ignoring trailing: Int) throws {
        let compared = max(1, image.width - trailing)
        width = max(1, compared / 16)
        count = image.height
        // Cropping first keeps the ignored pixels from blending into the last group.
        guard let part = image.cropping(to: CGRect(x: 0, y: 0, width: compared, height: count)) else {
            throw Failure.invalid
        }
        values = [UInt8](repeating: 0, count: width * count)
        try values.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: count, bitsPerComponent: 8, bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { throw Failure.invalid }
            context.interpolationQuality = .medium
            context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: count))
        }
    }

    mutating func grow(to count: Int, like other: Rows) {
        width = other.width
        values.append(contentsOf: repeatElement(0, count: count * width - values.count))
        self.count = count
    }

    mutating func shrink(to count: Int) {
        values.removeSubrange((count * width)...)
        self.count = count
    }

    mutating func copy(_ row: Int, of other: Rows, to target: Int) {
        values.replaceSubrange(
            target * width..<(target + 1) * width, with: other.values[row * width..<(row + 1) * width])
    }

    func differs(at row: Int, from other: Rows, at otherRow: Int) -> Bool {
        (0..<width).contains {
            abs(Int(values[row * width + $0]) - Int(other.values[otherRow * width + $0])) > Self.tolerance
        }
    }

    /// Whether a row shows more than a plain color.
    func isPatterned(_ row: Int) -> Bool {
        let line = values[row * width..<(row + 1) * width]
        return Int(line.max()!) - Int(line.min()!) > Self.tolerance
    }

    /// How far the content moved up since `old`, negative if it moved down, or nil if that isn’t certain.
    ///
    /// Compares whole rows first, which is the most precise. If that fails, only looks at what changed, which leaves
    /// out sidebars, bars at the bottom and other parts that stay in place.
    func distance(from old: Rows) -> Int? {
        var changed = [UInt8](repeating: 0, count: values.count)
        var changedRows = 0
        for row in 0..<count {
            var any = false
            for cell in row * width..<(row + 1) * width
            where abs(Int(values[cell]) - Int(old.values[cell])) > Self.tolerance {
                changed[cell] = 1
                any = true
            }
            if any { changedRows += 1 }
        }
        // A blinking cursor, for example. Slow scrolling adds up, since the reference stays the same.
        guard changedRows > count / 20 else { return 0 }
        if let distance = distanceOfWholeRows(from: old) { return distance }
        // Translucent bars change with the content behind them, so try without the edges first.
        return distance(from: old, changed: changed, within: count * 15 / 100..<count * 80 / 100)
            ?? distance(from: old, changed: changed, within: 0..<count)
    }

    private func distanceOfWholeRows(from old: Rows) -> Int? {
        // Rows that stay at the top belong to a fixed header.
        guard let top = (0..<count).first(where: { differs(at: $0, from: old, at: $0) }) else { return 0 }
        let patterned = (0..<count).map(isPatterned)
        let before = (0..<count).map(old.isPatterned)
        return values.withUnsafeBufferPointer { new in
            old.values.withUnsafeBufferPointer { previous in
                func differ(_ a: Int, _ b: Int) -> Bool {
                    for x in 0..<width
                    where abs(Int(previous[a * width + x]) - Int(new[b * width + x])) > Self.tolerance { return true }
                    return false
                }
                /// The share of rows with content that differ, or nil if too few have content to prove anything.
                func cost(_ distance: Int, step: Int) -> Double? {
                    var different = 0
                    var compared = 0
                    for row in stride(from: max(top, top - distance), to: min(count, count - distance), by: step) {
                        if differ(row + distance, row) {
                            different += 1
                            compared += 1
                        } else if patterned[row] || before[row + distance] {
                            compared += 1
                        }
                    }
                    return compared * step >= 40 ? Double(different) / Double(compared) : nil
                }
                func costs(_ range: ClosedRange<Int>, step: Int) -> [(distance: Int, cost: Double)] {
                    range.filter { $0 != 0 }.compactMap { distance in cost(distance, step: step).map { (distance, $0) } }
                }
                let reach = count - top - count / 10
                guard reach > 0 else { return nil }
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

    private struct Match {
        let distance: Int
        /// Changed cells that meet at this distance.
        let cells: Int
        let different: Int
        let rows: Int
        let differentRows: Int
        /// How many cells differ in each row, including those that didn't change.
        let differentAnywhere: Double
        var cost: Double { Double(different) / Double(cells) }
        var rowCost: Double { Double(differentRows) / Double(rows) }
        /// Prefers more evidence, and counts each difference four times.
        var score: Int { cells - 4 * different }
    }

    private func distance(from old: Rows, changed: [UInt8], within range: Range<Int>) -> Int? {
        values.withUnsafeBufferPointer { new in
            old.values.withUnsafeBufferPointer { previous in
                changed.withUnsafeBufferPointer { changed in
                    func match(_ distance: Int, step: Int) -> Match? {
                        var cells = 0
                        var different = 0
                        var rows = 0
                        var differentRows = 0
                        var differentAnywhere = 0
                        let first = max(range.lowerBound, range.lowerBound - distance)
                        let end = min(range.upperBound, range.upperBound - distance)
                        guard first < end else { return nil }
                        for row in stride(from: first, to: end, by: step) {
                            let from = (row + distance) * width
                            let to = row * width
                            var met: Int32 = 0
                            var unequal: Int32 = 0
                            var anywhere: Int32 = 0
                            for x in 0..<width {
                                let (a, b) = (previous[from + x], new[to + x])
                                let both = changed[from + x] & changed[to + x]
                                let differs: UInt8 = (a > b ? a &- b : b &- a) > UInt8(Self.tolerance) ? 1 : 0
                                met &+= Int32(both)
                                unequal &+= Int32(both & differs)
                                anywhere &+= Int32(differs)
                            }
                            cells += Int(met)
                            different += Int(unequal)
                            differentAnywhere += Int(anywhere)
                            if met > 0 { rows += 1 }
                            if unequal > 0 { differentRows += 1 }
                        }
                        guard cells > 0 else { return nil }
                        return Match(
                            distance: distance, cells: cells, different: different, rows: rows,
                            differentRows: differentRows,
                            differentAnywhere: Double(differentAnywhere * step) / Double(end - first))
                    }
                    // A smaller overlap can agree by chance.
                    let reach = count * 3 / 4
                    let rough = (-reach...reach).compactMap { $0 == 0 ? nil : match($0, step: 4) }
                    /// Compares all rows around a match, since skipped ones can hide an edge that is off by one.
                    func refined(_ near: Match, by cost: (Match) -> Double) -> Match? {
                        let fine = (near.distance - 12...near.distance + 12).compactMap {
                            $0 == 0 ? nil : match($0, step: 1)
                        }
                        // The edges of plain shapes may not count as changed, so all cells decide between neighbors.
                        guard let lowest = fine.map(cost).min() else { return nil }
                        let close = fine.filter { cost($0) <= lowest + 0.02 }
                        guard let best = close.min(by: { $0.differentAnywhere < $1.differentAnywhere }),
                            close.allSatisfy({
                                $0.distance == best.distance || $0.differentAnywhere > best.differentAnywhere
                            })
                        else { return nil }
                        return best
                    }
                    func others(than near: Match) -> [Match] { rough.filter { abs($0.distance - near.distance) > 8 } }

                    // Whole rows tell similar lines apart, such as those of a table.
                    let proven = rough.filter { $0.rows * 4 >= max(40, count / 20) }
                    if let near = proven.min(by: { $0.rowCost < $1.rowCost }),
                        let best = refined(near, by: \.rowCost), best.rowCost <= 0.1,
                        others(than: near).allSatisfy({
                            $0.rows * 4 < max(40, count / 20) || $0.rowCost >= best.rowCost + 0.2
                                || $0.differentAnywhere >= best.differentAnywhere * 1.5 + Double(width) / 20
                        })
                    {
                        return best.distance
                    }
                    // Some parts may move on their own, so settle for most of the content if nothing else comes close.
                    guard let near = rough.max(by: { $0.score < $1.score }), near.score > 0,
                        let best = refined(near, by: \.cost), best.cells >= width * 4
                    else { return nil }
                    let second = Double(others(than: near).map(\.score).max() ?? 0) / Double(near.score)
                    guard best.cost <= 0.1 && best.rows >= max(40, count / 10) && second <= 0.6
                        || best.cost <= 0.15 && best.rows >= count / 4 && second <= 0.3
                        || best.cost <= 0.35 && best.rows >= count / 2 && second <= 0
                    else { return nil }
                    return best.distance
                }
            }
        }
    }
}
