import SwiftUI

/// The settings of the selected chat, beside it. They apply from the next message on.
struct ChatSettings: View {
    @ObservedObject var library: ChatLibrary
    @ObservedObject var assistant: Assistant
    let zoom: Int
    let changeZoom: (Int) -> Void
    @State private var choosing = false
    @FocusState private var writing: Bool

    /// All models that take a temperature accept these.
    private static let creativity: [(name: String, temperature: Double)] = [("Low", 0.2), ("Medium", 0.6), ("High", 1)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ChatSetting("Model", note: retentionNote(info)) {
                    Button { choosing = true } label: { ChatSettingField(choice.name) }
                        .popover(isPresented: $choosing, arrowEdge: .leading) {
                            ChatModelPicker(library: library, assistant: assistant) { choosing = false }
                        }
                }
                if info?.temperature == true {
                    ChatSetting("Creativity") {
                        Menu {
                            Picker("Creativity", selection: options.temperature) {
                                Text("Auto").tag(Double?.none)
                                ForEach(Self.creativity, id: \.name) { Text($0.name).tag(Optional($0.temperature)) }
                            }.pickerStyle(.inline).labelsHidden()
                        } label: {
                            ChatSettingField(creativityName)
                        }
                    }
                }
                ChatSetting("Reasoning") {
                    Menu {
                        ReasoningPicker(choice: model, models: assistant.catalog).pickerStyle(.inline).labelsHidden()
                    } label: {
                        ChatSettingField(effortName(choice.effort))
                    }
                }
                if assistant.preferences.searches {
                    ChatSetting("Web Search", note: info?.tools == false ? "This model can’t use tools." : nil) {
                        Toggle("Let the model search", isOn: search).toggleStyle(.switch).controlSize(.small)
                            .disabled(info?.tools == false)
                    }
                }
                ChatSetting("Additional Instructions") { instructions }
                Divider()
                ChatSetting("Text Size") { textSize }
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
            .padding(14)
        }
    }

    private var choice: ModelChoice { library.model(for: library.selected) }

    private var info: ModelInfo? { assistant.catalog?.first { $0.id == choice.id } }

    private var model: Binding<ModelChoice?> {
        Binding(get: { choice }, set: { if let choice = $0 { library.choose(choice, for: library.selected) } })
    }

    private var options: Binding<ChatOptions> {
        Binding(get: { library.options(for: library.selected) }, set: { library.set($0, for: library.selected) })
    }

    private var search: Binding<Bool> {
        Binding(get: { options.wrappedValue.search != false }, set: { options.wrappedValue.search = $0 ? nil : false })
    }

    private var creativityName: String {
        guard let temperature = options.wrappedValue.temperature else { return "Auto" }
        return Self.creativity.first { $0.temperature == temperature }?.name ?? temperature.formatted()
    }

    private var instructions: some View {
        let text = Binding(
            get: { options.wrappedValue.instructions ?? "" }, set: { options.wrappedValue.instructions = $0 })
        return TextEditor(text: text)
            .font(.body).scrollContentBackground(.hidden).focused($writing)
            .padding(.horizontal, 5).padding(.vertical, 8).frame(height: 110)
            .overlay(alignment: .topLeading) {
                // Text that is still being converted may not be in the binding yet.
                if text.wrappedValue.isEmpty && !writing {
                    Text("Add instructions for this chat.").foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .modifier(ChatSettingShape())
            .accessibilityLabel("Additional Instructions")
            // Another chat has its own text and history of changes.
            .id(library.selected)
    }

    private var textSize: some View {
        HStack {
            Button("Zoom Out", systemImage: "minus") { changeZoom(zoomed(zoom, by: -5)) }.help("Zoom Out (⌘-)")
            Spacer()
            Button("\(zoom)%") { changeZoom(100) }.help("Actual Size (⌘0)")
            Spacer()
            Button("Zoom In", systemImage: "plus") { changeZoom(zoomed(zoom, by: 5)) }.help("Zoom In (⌘+)")
        }
        .labelStyle(.iconOnly).padding(.horizontal, 10).frame(height: 30).modifier(ChatSettingShape())
    }
}

/// The list of models, which sets the one of the selected chat.
struct ChatModelPicker: View {
    @ObservedObject var library: ChatLibrary
    @ObservedObject var assistant: Assistant
    let close: () -> Void

    var body: some View {
        ChatModelList(
            models: assistant.catalog, recent: library.recentModels, current: library.model(for: library.selected),
            issue: assistant.catalogIssue
        ) {
            library.choose($0, for: library.selected)
            close()
        }
        .task { await assistant.refreshModels() }
    }
}

/// A setting with its name above it.
private struct ChatSetting<Content: View>: View {
    let title: String
    let note: String?
    let content: Content

    init(_ title: String, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            content.accessibilityHint(title)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The current value of a setting that opens a list.
private struct ChatSettingField: View {
    let value: String

    init(_ value: String) { self.value = value }

    var body: some View {
        HStack {
            Text(value).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10).frame(height: 30).contentShape(.rect).modifier(ChatSettingShape())
    }
}

private struct ChatSettingShape: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        content.background(.quinary, in: shape).overlay { shape.strokeBorder(.separator) }
    }
}
