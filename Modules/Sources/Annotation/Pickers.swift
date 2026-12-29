import Controls
import ImageAccess
import SwiftUI

struct ToolPicker: View {
    @ObservedObject var session: AnnotationSession
    /// Whether to show which tool is chosen.
    let active: Bool
    let choose: (Tool) -> Void

    var body: some View {
        ForEach(Tool.allCases, id: \.self) { tool in
            Choice(help: tool.help, label: tool.title, selected: active && session.tool == tool) {
                choose(tool)
            } content: {
                Image(systemName: tool.symbol)
            }
        }
    }
}

struct StylePicker: View {
    @ObservedObject var session: AnnotationSession

    var body: some View {
        ForEach(Ink.allCases, id: \.self) { ink in
            Choice(help: ink.title, label: ink.title, selected: session.ink == ink) {
                session.ink = ink
            } content: {
                Circle().fill(Color(nsColor: ink.color)).frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.3)))
            }
        }
        Divider().frame(height: 20)
        ForEach(Weight.allCases, id: \.self) { weight in
            Choice(help: weight.title, label: weight.title, selected: session.weight == weight) {
                session.weight = weight
            } content: {
                Circle().frame(width: 4 + weight.line, height: 4 + weight.line)
            }
        }
    }
}

struct HistoryButtons: View {
    @ObservedObject var session: AnnotationSession
    let canvas: AnnotationCanvas

    var body: some View {
        step("Undo", "Undo (⌘Z)", "arrow.uturn.backward", enabled: session.history.canUndo) { canvas.undo() }
        step("Redo", "Redo (⇧⌘Z)", "arrow.uturn.forward", enabled: session.history.canRedo) { canvas.redo() }
    }

    private func step(
        _ title: String, _ help: String, _ symbol: String, enabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 28, height: 26).contentShape(.rect)
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.35).hint(help).accessibilityLabel(title)
    }
}

private struct Choice<Content: View>: View {
    let help: String
    let label: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            content.frame(width: 28, height: 26)
                .background(selected ? Color.accentColor.opacity(0.28) : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .hint(help).accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension Tool {
    var title: String {
        switch self {
        case .pen: "Pen"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .text: "Text"
        case .mosaic: "Mosaic"
        case .blackOut: "Black Out"
        }
    }

    var help: String {
        self == .mosaic ? "Mosaic. Use Black Out for sensitive information." : title
    }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .text: "textformat"
        case .mosaic: "checkerboard.rectangle"
        case .blackOut: "rectangle.fill"
        }
    }
}

private extension Ink {
    var title: String {
        switch self {
        case .red: "Red"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .black: "Black"
        case .white: "White"
        }
    }
}

private extension Weight {
    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}
