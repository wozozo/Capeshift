import Foundation

enum Tool: CaseIterable {
    case pen, arrow, rectangle, text, mosaic, blackOut

    /// Whether it uses the chosen color and size.
    var hasStyle: Bool { self != .mosaic && self != .blackOut }
}

enum Ink: CaseIterable { case red, yellow, green, blue, black, white }

/// Sizes are in points.
enum Weight: CaseIterable {
    case small, medium, large

    var line: CGFloat {
        switch self {
        case .small: 2
        case .medium: 4
        case .large: 8
        }
    }

    var font: CGFloat {
        switch self {
        case .small: 16
        case .medium: 24
        case .large: 36
        }
    }
}

/// Something drawn on the image, in image pixels from the top left.
struct Mark: Equatable {
    enum Shape: Equatable {
        case pen([CGPoint]), arrow(from: CGPoint, to: CGPoint), rectangle(CGRect)
        case text(String, at: CGPoint), mosaic(CGRect), blackOut(CGRect)
    }

    var shape: Shape
    var ink: Ink
    var weight: Weight

    /// Returns nil for text and for shapes too small to see, such as a click without a drag.
    static func drawn(_ tool: Tool, _ path: [CGPoint], ink: Ink, weight: Weight) -> Mark? {
        guard let start = path.first, let end = path.last else { return nil }
        let area = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
        if [.rectangle, .mosaic, .blackOut].contains(tool), min(area.width, area.height) < 2 { return nil }
        let shape: Shape
        switch tool {
        case .pen: shape = .pen(path)
        case .arrow:
            guard hypot(area.width, area.height) >= 2 else { return nil }
            shape = .arrow(from: start, to: end)
        case .rectangle: shape = .rectangle(area)
        case .mosaic: shape = .mosaic(area)
        case .blackOut: shape = .blackOut(area)
        case .text: return nil
        }
        return Mark(shape: shape, ink: ink, weight: weight)
    }
}

struct MarkHistory {
    private(set) var marks = [Mark]()
    private var past = [[Mark]]()
    private var future = [[Mark]]()

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func add(_ mark: Mark) { change(to: marks + [mark]) }

    /// Blank text adds nothing, or removes the text it replaces.
    mutating func setText(_ mark: Mark, replacing index: Int?) {
        guard case .text(let content, _) = mark.shape else { return }
        let blank = content.allSatisfy(\.isWhitespace)
        var next = marks
        if let index {
            next.replaceSubrange(index...index, with: blank ? [] : [mark])
        } else if !blank {
            next.append(mark)
        }
        if next != marks { change(to: next) }
    }

    mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(marks)
        marks = previous
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(marks)
        marks = next
    }

    private mutating func change(to next: [Mark]) {
        past.append(marks)
        future = []
        marks = next
    }
}
