import SwiftUI

/// What the model did with a tool, on one line, with what came of it below.
struct StepRow: View {
    let step: ChatStep
    /// Whether the answer is still arriving.
    let running: Bool
    let scale: CGFloat

    var body: some View {
        switch step.kind {
        case ChatStep.search:
            row("globe", "Search web: ", busy: running && !step.isFinished) {
                if let problem = step.problem { SearchProblemText(message: problem) }
            }
        case ChatStep.question:
            row("questionmark.bubble", "Ask Question: ", busy: false) {
                if let answer = step.answer {
                    Text(answer).foregroundStyle(.primary).textSelection(.enabled)
                } else if step.dismissed == true {
                    Text("Dismissed")
                }
            }
        // A tool of a later version.
        default: EmptyView()
        }
    }

    private func row(
        _ icon: String, _ title: String, busy: Bool, @ViewBuilder result: () -> some View
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).frame(width: 18 * scale).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title + step.text).help(step.text)
                        // The card with the whole question is gone once it is answered.
                        .lineLimit(step.kind == ChatStep.question ? nil : 1)
                    if busy { ProgressView().controlSize(.mini) }
                }
                result()
            }
        }
        .font(.system(size: 13 * scale)).foregroundStyle(.secondary)
    }
}

/// Why a search failed, with the way to fix it.
struct SearchProblemText: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(message)
            if message == ChatSearch.Problem.off.message, let console = ChatSearch.console {
                Link("Open Console", destination: console)
            }
        }
    }
}

/// The pages that the searches of an answer found. The answer may not use all of them.
struct SourceList: View {
    let sources: [(title: String, url: URL)]
    let scale: CGFloat

    var body: some View {
        DisclosureGroup("Sources") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(sources, id: \.url) { source in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Link(source.title, destination: source.url).lineLimit(1).help(source.url.absoluteString)
                        Text(source.url.host() ?? "").foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        }
        .font(.system(size: 13 * scale)).foregroundStyle(.secondary)
    }
}

/// A question of the model with its options.
struct QuestionCard: View {
    let question: ChatQuestion
    /// The option that Return chooses. Nil if it would send typed text, or nothing.
    let highlighted: Int?
    let scale: CGFloat
    let choose: (String) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label("Ask User Question", systemImage: "questionmark.bubble").font(.system(size: 12 * scale))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Dismiss (Esc)")
            }
            .padding(.horizontal, 8)
            HeightLimit(height: 240) {
                ViewThatFits(in: .vertical) {
                    content
                    ScrollViewReader { proxy in
                        ScrollView { content }
                            .onChange(of: highlighted) { if let highlighted { proxy.scrollTo(highlighted) } }
                    }
                }
            }
        }
        .padding(8).padding(.top, 2)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(question.text).font(.system(size: 14 * scale, weight: .medium)).textSelection(.enabled)
                .padding(.horizontal, 8).padding(.bottom, 6)
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                OptionButton(number: index + 1, text: option, highlighted: index == highlighted, scale: scale) {
                    choose(option)
                }
                .id(index)
            }
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// As high as its content, up to a limit. A frame with a maximum would always take all of it.
private struct HeightLimit: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? size.width, height: min(size.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct OptionButton: View {
    let number: Int
    let text: String
    let highlighted: Bool
    let scale: CGFloat
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(number)").foregroundStyle(.secondary).monospacedDigit()
                Text(text).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13 * scale)).padding(.horizontal, 8).padding(.vertical, 7).contentShape(.rect)
            .background(highlighted ? AnyShapeStyle(.quaternary) : hovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear),
                in: .rect(cornerRadius: 9))
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityLabel("\(number), \(text)").accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}
