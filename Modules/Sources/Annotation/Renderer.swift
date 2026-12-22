import AppKit
import CommandAPI
import ImageAccess

extension Ink {
    var color: NSColor {
        switch self {
        case .red: NSColor(srgbRed: 0.96, green: 0.2, blue: 0.18, alpha: 1)
        case .yellow: NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)
        case .green: NSColor(srgbRed: 0.16, green: 0.72, blue: 0.3, alpha: 1)
        case .blue: NSColor(srgbRed: 0.05, green: 0.48, blue: 1, alpha: 1)
        case .black: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        case .white: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        }
    }
}

/// Draws marks the same way on screen and in the exported image.
struct Renderer {
    /// Pixels per point.
    let scale: CGFloat

    static func font(_ weight: Weight, scale: CGFloat) -> NSFont {
        .systemFont(ofSize: weight.font * scale, weight: .bold)
    }

    func flatten(_ marks: [Mark], on frame: Frame) throws -> Frame {
        Frame(try composite(marks, on: frame.pixels), scale: scale)
    }

    func composite(_ marks: [Mark], on base: CGImage) throws -> CGImage {
        let context = try bitmap(width: base.width, height: base.height)
        context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        context.translateBy(x: 0, y: CGFloat(base.height))
        context.scaleBy(x: 1, y: -1)
        for mark in marks { try draw(mark, below: result(of: context), in: context) }
        return try result(of: context)
    }

    /// Expects a context in image pixels from the top left. Only a mosaic reads `below`, the image under the mark.
    /// It must include earlier marks, or the mosaic would bring back what they hide.
    func draw(_ mark: Mark, below: @autoclosure () throws -> CGImage, in context: CGContext) throws {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(mark.ink.color.cgColor)
        context.setFillColor(mark.ink.color.cgColor)
        context.setLineWidth(mark.weight.line * scale)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch mark.shape {
        case .pen(let points):
            guard let first = points.first else { return }
            context.move(to: first)
            // A single point still needs a segment to leave a dot.
            for point in points.count == 1 ? points : Array(points.dropFirst()) { context.addLine(to: point) }
            context.strokePath()
        case .arrow(let start, let end):
            drawArrow(from: start, to: end, width: mark.weight.line * scale, in: context)
        case .rectangle(let area):
            context.stroke(area)
        case .text(let content, let origin):
            let previous = NSGraphicsContext.current
            defer { NSGraphicsContext.current = previous }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            text(content, mark).draw(
                with: CGRect(origin: origin, size: size(of: content, mark)), options: .usesLineFragmentOrigin)
        case .mosaic(let area):
            try drawMosaic(area, of: below(), in: context)
        case .blackOut(let area):
            context.setShouldAntialias(false)
            context.setFillColor(Ink.black.color.cgColor)
            context.fill(area.integral)
        }
    }

    /// Returns the topmost text at the point unless something hides it there.
    func text(at point: CGPoint, in marks: [Mark]) -> Int? {
        for (index, mark) in marks.enumerated().reversed() {
            switch mark.shape {
            case .mosaic(let area), .blackOut(let area):
                if area.integral.contains(point) { return nil }
            case .text(let content, let origin):
                if CGRect(origin: origin, size: size(of: content, mark)).contains(point) { return index }
            case .pen, .arrow, .rectangle: continue
            }
        }
        return nil
    }

    private func text(_ content: String, _ mark: Mark) -> NSAttributedString {
        NSAttributedString(
            string: content,
            attributes: [.font: Self.font(mark.weight, scale: scale), .foregroundColor: mark.ink.color])
    }

    private func size(of content: String, _ mark: Mark) -> CGSize {
        let limit = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let size = text(content, mark).boundingRect(with: limit, options: .usesLineFragmentOrigin).size
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    private func drawArrow(from start: CGPoint, to end: CGPoint, width: CGFloat, in context: CGContext) {
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 0 else { return }
        let head = min(width * 4, length)
        let unit = CGPoint(x: (end.x - start.x) / length, y: (end.y - start.y) / length)
        let neck = CGPoint(x: end.x - unit.x * head, y: end.y - unit.y * head)
        // Stopping at the neck keeps the round cap from blunting the tip.
        if length > head {
            context.move(to: start)
            context.addLine(to: neck)
            context.strokePath()
        }
        let side = CGPoint(x: -unit.y * head * 0.45, y: unit.x * head * 0.45)
        context.move(to: end)
        context.addLine(to: CGPoint(x: neck.x + side.x, y: neck.y + side.y))
        context.addLine(to: CGPoint(x: neck.x - side.x, y: neck.y - side.y))
        context.closePath()
        context.fillPath()
    }

    private func drawMosaic(_ requested: CGRect, of image: CGImage, in context: CGContext) throws {
        let area = requested.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !area.isEmpty, let crop = image.cropping(to: area) else { return }
        let buffer = try bitmap(width: crop.width, height: crop.height)
        buffer.draw(crop, in: CGRect(origin: .zero, size: area.size))
        guard let data = buffer.data else { throw Failure.invalid }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let row = buffer.bytesPerRow
        let block = max(1, Int((16 * scale).rounded()))
        // Scaling down with Core Graphics would mix in colors from neighboring blocks.
        for top in stride(from: 0, to: crop.height, by: block) {
            for left in stride(from: 0, to: crop.width, by: block) {
                let rows = top..<min(top + block, crop.height)
                let columns = left..<min(left + block, crop.width)
                for channel in 0..<4 {
                    var sum = 0
                    for y in rows { for x in columns { sum += Int(bytes[y * row + x * 4 + channel]) } }
                    let average = UInt8(sum / (rows.count * columns.count))
                    for y in rows { for x in columns { bytes[y * row + x * 4 + channel] = average } }
                }
            }
        }
        context.setShouldAntialias(false)
        context.interpolationQuality = .none
        context.translateBy(x: area.minX, y: area.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(try result(of: buffer), in: CGRect(origin: .zero, size: area.size))
    }

    private func bitmap(width: Int, height: Int) throws -> CGContext {
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.message("Couldn’t edit the image.") }
        return context
    }

    private func result(of context: CGContext) throws -> CGImage {
        guard let image = context.makeImage() else { throw Failure.message("Couldn’t edit the image.") }
        return image
    }
}
