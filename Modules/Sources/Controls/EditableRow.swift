import SwiftUI

/// An item in a settings list, with buttons to edit and to delete it.
public struct EditableRow<Label: View>: View {
    private let name: String
    private let edit: () -> Void
    private let delete: () -> Void
    private let label: Label
    @State private var deleting = false

    /// `delete` runs after the user confirms. The label fills the row, so it needs a spacer.
    public init(
        name: String, edit: @escaping () -> Void, delete: @escaping () -> Void, @ViewBuilder label: () -> Label
    ) {
        self.name = name
        self.edit = edit
        self.delete = delete
        self.label = label()
    }

    public var body: some View {
        HStack(spacing: 12) {
            label
            Group {
                Button(action: edit) { Image(systemName: "pencil") }.accessibilityLabel("Edit \(name)")
                Button { deleting = true } label: { Image(systemName: "trash") }.accessibilityLabel("Delete \(name)")
            }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .alert("Delete “\(name)”? This can’t be undone.", isPresented: $deleting) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Delete", role: .destructive, action: delete)
        }
    }
}
