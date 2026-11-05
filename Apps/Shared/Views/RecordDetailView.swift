import AppCore
import SwiftUI
import VaultCore

struct RecordDetailView: View {
    @Environment(AppModel.self) private var model
    let record: Record
    @State private var confirmPurge = false

    var body: some View {
        let template = record.template
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(template)

                let rows = record.displayFields
                if rows.isEmpty {
                    Text("No details yet.").foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider().padding(.leading, 14) }
                            FieldRow(label: row.label, value: row.value, kind: row.kind)
                        }
                    }
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                footer
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .toolbar {
            ToolbarItemGroup {
                if record.isTrashed {
                    Button("Restore") { model.restore(record.id) }
                    Button("Delete Permanently", role: .destructive) { confirmPurge = true }
                } else {
                    Button {
                        model.toggleFavorite(record.id)
                    } label: {
                        Label("Favorite", systemImage: record.favorite ? "star.fill" : "star")
                            .foregroundStyle(record.favorite ? AnyShapeStyle(.yellow) : AnyShapeStyle(.primary))
                    }
                    .help(record.favorite ? "Remove from favorites" : "Add to favorites")

                    Button("Edit") { model.edit(record) }
                        .keyboardShortcut("e", modifiers: .command)
                }
            }
        }
        .disabled(model.isReadOnly)
        .confirmationDialog("Permanently delete “\(record.displayTitle)”?", isPresented: $confirmPurge) {
            Button("Delete Permanently", role: .destructive) { model.purge(record.id) }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private func header(_ template: RecordTemplate) -> some View {
        HStack(spacing: 14) {
            TemplateIcon(template: template, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.displayTitle)
                    .font(.title.weight(.semibold))
                    .textSelection(.enabled)
                Text(template.name)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                ForEach(Array(record.history.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider().padding(.leading, 14) }
                    HStack {
                        Text(row.label)
                        Spacer(minLength: 8)
                        Text(row.date.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let trashed = record.trashedAt, let removal = record.permanentDeletionDate {
                Text("Deleted \(trashed.formatted(date: .abbreviated, time: .shortened)). Removed permanently on \(removal.formatted(date: .abbreviated, time: .omitted)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

}

/// One read-only field with reveal / copy / open actions.
struct FieldRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isScreenCaptured) private var isScreenCaptured
    let label: String
    let value: String
    let kind: FieldKind
    @State private var revealed = false

    /// A revealed secret is hidden again after this long, so it isn't left on screen.
    static let revealDuration: Duration = .seconds(30)

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                valueText
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                if kind.isConcealed {
                    iconButton(revealed ? "eye.slash" : "eye", help: revealed ? "Hide" : "Reveal") { revealed.toggle() }
                        .disabled(isScreenCaptured)
                }
                if kind == .url, let url = WebAddress.openableURL(value) {
                    iconButton("arrow.up.forward.square", help: "Open in browser") { openURL(url) }
                }
                iconButton("doc.on.doc", help: "Copy \(label)") { copy() }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: copy)
        .task(id: revealed) {
            guard revealed else { return }
            try? await Task.sleep(for: Self.revealDuration)
            revealed = false
        }
        .onChange(of: scenePhase) { if scenePhase != .active { revealed = false } }
        .onChange(of: isScreenCaptured, initial: true) { if isScreenCaptured { revealed = false } }
    }

    private func copy() { model.copy(kind.copyable(value), label: label) }

    @ViewBuilder
    private var valueText: some View {
        if kind.isConcealed {
            // No text selection on secrets: copying must go through the managed clipboard.
            Text(revealed ? kind.displayed(value) : kind.masked(value))
                .font(.body.monospaced())
                .accessibilityLabel(label)
                .accessibilityValue(revealed ? kind.displayed(value) : "hidden")
        } else if kind == .multiline {
            Text(value)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(kind.displayed(value))
                .textSelection(.enabled)
        }
    }

    private func iconButton(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }
}
