import SwiftUI

/// A searchable list of models, with the ones used last at the top.
struct ChatModelList: View {
    private struct Row: Identifiable {
        let id: String
        let model: ModelInfo
    }

    let models: [ModelInfo]?
    let recent: [ModelChoice]
    let current: ModelChoice
    let issue: String?
    let choose: (ModelChoice) -> Void
    @State private var query = ""
    @State private var highlighted: String?
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search models…", text: $query)
                .textFieldStyle(.plain).font(.title3).padding(.horizontal, 16).frame(height: 44)
                .focused($searching)
                .onSubmit { if let row = rows.first(where: { $0.id == highlighted }) { pick(row.model) } }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
            Divider()
            list
            if let note = retentionNote(rows.first { $0.id == highlighted }?.model) {
                Divider()
                Text(note).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .frame(width: 420, height: 400)
        .onAppear {
            searching = true
            highlightCurrent()
        }
        .onChange(of: models) { highlightCurrent() }
        .onChange(of: query) { highlighted = rows.first?.id }
    }

    @ViewBuilder private var list: some View {
        if models == nil {
            Group {
                if let issue { Text(issue).foregroundStyle(.secondary) } else { ProgressView().controlSize(.small) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        section("Recently Used", recentRows)
                        section("Models", otherRows)
                    }.padding(8)
                }
                .onChange(of: highlighted) { if let highlighted { proxy.scrollTo(highlighted) } }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ rows: [Row]) -> some View {
        if !rows.isEmpty {
            Text(title).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 6)
            ForEach(rows) { row in
                Button { pick(row.model) } label: {
                    HStack {
                        Image(systemName: "checkmark").opacity(row.model.id == current.id ? 1 : 0)
                        Text(row.model.name)
                        Spacer()
                        if row.model.trains == true { Text("Trains on Your Text").foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 8).frame(height: 32).contentShape(.rect)
                    .background(row.id == highlighted ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
                }
                .buttonStyle(.plain).id(row.id)
                .accessibilityAddTraits(row.model.id == current.id ? .isSelected : [])
                .onHover { if $0 { highlighted = row.id } }
            }
        }
    }

    private var rows: [Row] { recentRows + otherRows }

    private var found: [ModelInfo] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return (models ?? []).filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }

    private var recentRows: [Row] {
        recent.compactMap { choice in found.first { $0.id == choice.id } }.map { Row(id: "recent:" + $0.id, model: $0) }
    }

    private var otherRows: [Row] {
        found.filter { model in !recent.contains { $0.id == model.id } }.map { Row(id: $0.id, model: $0) }
    }

    private func highlightCurrent() {
        highlighted = rows.first { $0.model.id == current.id }?.id ?? rows.first?.id
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let rows = rows
        guard !rows.isEmpty else { return .handled }
        let index = rows.firstIndex { $0.id == highlighted } ?? 0
        highlighted = rows[min(max(index + step, 0), rows.count - 1)].id
        return .handled
    }

    private func pick(_ model: ModelInfo) { choose(model.choice(keeping: current.effort)) }
}
