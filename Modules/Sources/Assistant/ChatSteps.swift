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
                    Text(title + step.text).lineLimit(1).truncationMode(.tail).help(step.text)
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
