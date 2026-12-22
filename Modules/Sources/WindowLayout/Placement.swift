import CoreGraphics

// All frames use Accessibility coordinates: the primary display's top-left is the origin and y grows downward.
enum Placement: String, CaseIterable {
    case left, right, top, bottom
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
    case maximize, center, restore, previousDisplay, nextDisplay

    private typealias Span = (from: CGFloat, to: CGFloat)

    func frame(in visible: CGRect) -> CGRect? {
        let full: Span = (0, 1), head: Span = (0, 0.5), tail: Span = (0.5, 1)
        switch self {
        case .left: return Self.slice(visible, head, full)
        case .right: return Self.slice(visible, tail, full)
        case .top: return Self.slice(visible, full, head)
        case .bottom: return Self.slice(visible, full, tail)
        case .topLeft: return Self.slice(visible, head, head)
        case .topRight: return Self.slice(visible, tail, head)
        case .bottomLeft: return Self.slice(visible, head, tail)
        case .bottomRight: return Self.slice(visible, tail, tail)
        case .firstThird: return Self.thirds(visible, 0, 1)
        case .centerThird: return Self.thirds(visible, 1, 2)
        case .lastThird: return Self.thirds(visible, 2, 3)
        case .firstTwoThirds: return Self.thirds(visible, 0, 2)
        case .lastTwoThirds: return Self.thirds(visible, 1, 3)
        case .maximize: return Self.slice(visible, full, full)
        case .center, .restore, .previousDisplay, .nextDisplay: return nil
        }
    }

    private static func thirds(_ visible: CGRect, _ from: CGFloat, _ to: CGFloat) -> CGRect {
        let span: Span = (from / 3, to / 3)
        return visible.height > visible.width ? slice(visible, (0, 1), span) : slice(visible, span, (0, 1))
    }

    private static func slice(_ visible: CGRect, _ x: Span, _ y: Span) -> CGRect {
        roundedEdges(
            CGRect(
                x: visible.minX + visible.width * x.from, y: visible.minY + visible.height * y.from,
                width: visible.width * (x.to - x.from), height: visible.height * (y.to - y.from)))
    }
}

// Round edges instead of sizes so that neighboring windows share the same edge.
private func roundedEdges(_ rect: CGRect) -> CGRect {
    let x = rect.minX.rounded(), y = rect.minY.rounded()
    return CGRect(x: x, y: y, width: rect.maxX.rounded() - x, height: rect.maxY.rounded() - y)
}

func centered(_ size: CGSize, in visible: CGRect) -> CGRect {
    let origin = CGPoint(
        x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded())
    return fitted(size, at: CGRect(origin: origin, size: size), in: visible)
}

// Keeps the top-left corner reachable even if the window is larger than the display.
func fitted(_ actual: CGSize, at target: CGRect, in visible: CGRect) -> CGRect {
    CGRect(
        x: max(visible.minX, min(target.minX, visible.maxX - actual.width)),
        y: max(visible.minY, min(target.minY, visible.maxY - actual.height)),
        width: actual.width, height: actual.height)
}

func transferred(_ frame: CGRect, from: CGRect, to: CGRect) -> CGRect {
    let x = to.width / from.width, y = to.height / from.height
    return roundedEdges(
        CGRect(
            x: to.minX + (frame.minX - from.minX) * x, y: to.minY + (frame.minY - from.minY) * y,
            width: frame.width * x, height: frame.height * y))
}

func displayIndex(of frame: CGRect, in screens: [CGRect]) -> Int? {
    func overlap(_ index: Int) -> CGFloat {
        let shared = screens[index].intersection(frame)
        return shared.isNull ? 0 : shared.width * shared.height
    }
    func distance(_ index: Int) -> CGFloat {
        hypot(screens[index].midX - frame.midX, screens[index].midY - frame.midY)
    }
    return screens.indices.max {
        overlap($0) == overlap($1) ? distance($0) > distance($1) : overlap($0) < overlap($1)
    }
}

func neighbor(of index: Int, in screens: [CGRect], offset: Int) -> Int? {
    let order = screens.indices.sorted {
        (screens[$0].minX, screens[$0].minY) < (screens[$1].minX, screens[$1].minY)
    }
    guard order.count > 1, let position = order.firstIndex(of: index) else { return nil }
    return order[(position + offset % order.count + order.count) % order.count]
}

struct RestoreHistory<ID: Hashable> {
    private var entries = [ID: (original: CGRect, placed: CGRect)]()

    // A window that moved since its last placement was moved by hand, so restore to that position instead.
    mutating func record(_ id: ID, from current: CGRect, to placed: CGRect) {
        let previous = entries[id].flatMap { isClose($0.placed, current) ? $0.original : nil }
        entries[id] = (previous ?? current, placed)
    }

    func original(_ id: ID) -> CGRect? { entries[id]?.original }

    mutating func forget(_ id: ID) { entries[id] = nil }

    private func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.maxX - b.maxX) <= 1 && abs(a.maxY - b.maxY) <= 1
    }
}
