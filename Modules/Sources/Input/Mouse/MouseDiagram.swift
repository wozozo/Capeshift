import SwiftUI

struct ButtonNumber: View {
    let button: MouseButton
    let selected: Bool

    var body: some View {
        Text(String((MouseDiagram.order.firstIndex(of: button) ?? 0) + 1))
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(selected ? Color.white : Color.primary)
            .frame(width: 18, height: 18)
            .background(selected ? Color.accentColor : Color(nsColor: .controlBackgroundColor), in: .circle)
            .overlay(Circle().stroke(selected ? Color.accentColor : Color.secondary.opacity(0.55), lineWidth: 0.8))
            .accessibilityHidden(true)
    }
}

struct MouseDiagram: View {
    // Follow the two views from front to back, then the thumb rest.
    static let order: [MouseButton] = [.middle, .shift, .gesture, .forward, .back, .panel]
    @Binding var selected: MouseButton

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Top view").font(.caption).foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                top
                marker(.middle, x: 129, y: 29)
                marker(.shift, x: 129, y: 56)
            }.frame(width: 145, height: 124)
            Text("Left side · Front ←").font(.caption).foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                side
                marker(.gesture, x: 26, y: 12)
                marker(.forward, x: 52, y: 12)
                marker(.back, x: 77, y: 12)
                marker(.panel, x: 120, y: 89)
            }.frame(width: 145, height: 101)
        }
    }

    private func marker(_ button: MouseButton, x: CGFloat, y: CGFloat) -> some View {
        Button {
            selected = button
        } label: {
            ButtonNumber(button: button, selected: selected == button)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(button.name).help(button.name)
        .accessibilityAddTraits(selected == button ? .isSelected : [])
        .position(x: x, y: y)
    }

    private func part(_ button: MouseButton, width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat, angle: Double = 0)
        -> some View
    {
        Button {
            selected = button
        } label: {
            Capsule()
                .fill(selected == button ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                .overlay(Capsule().stroke(.secondary, lineWidth: 0.8))
                .frame(width: width, height: height)
                .padding(2).contentShape(Rectangle())
        }
        .buttonStyle(.plain).rotationEffect(.degrees(angle)).position(x: x, y: y)
        .accessibilityHidden(true)
    }

    private var top: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 48, y: 48))
                path.addLine(to: CGPoint(x: 49, y: 19))
                path.addQuadCurve(to: CGPoint(x: 67, y: 4), control: CGPoint(x: 50, y: 0))
                path.addCurve(
                    to: CGPoint(x: 103, y: 24), control1: CGPoint(x: 89, y: 10), control2: CGPoint(x: 100, y: 11))
                path.addCurve(
                    to: CGPoint(x: 106, y: 94), control1: CGPoint(x: 107, y: 39), control2: CGPoint(x: 109, y: 80))
                path.addCurve(
                    to: CGPoint(x: 56, y: 113), control1: CGPoint(x: 102, y: 118), control2: CGPoint(x: 78, y: 129))
                path.addQuadCurve(to: CGPoint(x: 26, y: 79), control: CGPoint(x: 23, y: 92))
                path.addQuadCurve(to: CGPoint(x: 48, y: 48), control: CGPoint(x: 33, y: 53))
                path.closeSubpath()
            }.fill(.quaternary).stroke(.secondary, lineWidth: 1)
            Path { path in
                path.move(to: CGPoint(x: 48, y: 48))
                path.addLine(to: CGPoint(x: 51, y: 98))
                path.addQuadCurve(to: CGPoint(x: 31, y: 78), control: CGPoint(x: 27, y: 88))
                path.addQuadCurve(to: CGPoint(x: 48, y: 56), control: CGPoint(x: 38, y: 58))
                path.addLine(to: CGPoint(x: 105, y: 43))
                path.move(to: CGPoint(x: 76, y: 7))
                path.addLine(to: CGPoint(x: 76, y: 49))
            }.stroke(.secondary, lineWidth: 0.8)
            Capsule().fill(.secondary).frame(width: 6, height: 17).position(x: 50, y: 67)
            Circle().fill(.secondary).frame(width: 3, height: 3).position(x: 76, y: 67)
            leader(.middle, from: CGPoint(x: 82, y: 29), to: CGPoint(x: 120, y: 29))
            leader(.shift, from: CGPoint(x: 81, y: 56), to: CGPoint(x: 120, y: 56))
            part(.middle, width: 12, height: 25, x: 76, y: 29)
            ForEach(-2...2, id: \.self) { i in
                Rectangle().fill(.secondary).frame(width: 8, height: 0.7).position(x: 76, y: 29 + CGFloat(i * 3))
            }.allowsHitTesting(false)
            part(.shift, width: 10, height: 13, x: 76, y: 56)
        }
    }

    private var side: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 4, y: 65))
                path.addCurve(
                    to: CGPoint(x: 91, y: 25), control1: CGPoint(x: 10, y: 59), control2: CGPoint(x: 74, y: 25))
                path.addCurve(
                    to: CGPoint(x: 141, y: 63), control1: CGPoint(x: 108, y: 23), control2: CGPoint(x: 134, y: 49))
                path.addQuadCurve(to: CGPoint(x: 64, y: 83), control: CGPoint(x: 133, y: 91))
                path.addLine(to: CGPoint(x: 23, y: 81))
                path.addLine(to: CGPoint(x: 5, y: 70))
                path.closeSubpath()
            }.fill(.quaternary).stroke(.secondary, lineWidth: 1)
            Path { path in
                path.move(to: CGPoint(x: 5, y: 69))
                path.addLine(to: CGPoint(x: 81, y: 38))
                path.move(to: CGPoint(x: 47, y: 53))
                path.addQuadCurve(to: CGPoint(x: 65, y: 83), control: CGPoint(x: 54, y: 79))
            }.stroke(.secondary, lineWidth: 0.8)
            Capsule().fill(.secondary).frame(width: 23, height: 8).rotationEffect(.degrees(-18)).position(x: 92, y: 32)
            leader(.gesture, from: CGPoint(x: 26, y: 21), to: CGPoint(x: 39, y: 62))
            leader(.forward, from: CGPoint(x: 52, y: 21), to: CGPoint(x: 61, y: 53))
            leader(.back, from: CGPoint(x: 77, y: 21), to: CGPoint(x: 78, y: 46))
            leader(.panel, from: CGPoint(x: 113, y: 83), to: CGPoint(x: 100, y: 69))
            part(.gesture, width: 16, height: 8, x: 39, y: 62, angle: -21)
            part(.forward, width: 16, height: 8, x: 61, y: 53, angle: -21)
            part(.back, width: 16, height: 8, x: 78, y: 46, angle: -21)
            part(.panel, width: 62, height: 21, x: 93, y: 65, angle: -9)
        }
    }

    private func leader(_ button: MouseButton, from: CGPoint, to: CGPoint) -> some View {
        Path { path in
            path.move(to: from)
            path.addLine(to: to)
        }
        .stroke(selected == button ? Color.accentColor : Color.secondary, lineWidth: selected == button ? 1.6 : 0.8)
        .allowsHitTesting(false)
    }
}
