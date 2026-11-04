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

                let rows = fieldRows(template)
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
                    .disabled(model.isReadOnly)

                    Button("Edit") { model.edit(record) }
                        .keyboardShortcut("e", modifiers: .command)
                        .disabled(model.isReadOnly)
                }
            }
        }
        .confirmationDialog("Permanently delete “\(record.title)”?", isPresented: $confirmPurge) {
            Button("Delete Permanently", role: .destructive) { model.purge(record.id) }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private func header(_ template: RecordTemplate) -> some View {
        HStack(spacing: 14) {
            TemplateIcon(template: template, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title.isEmpty ? "Untitled" : record.title)
                    .font(.title.weight(.semibold))
                    .textSelection(.enabled)
                Text(template.name)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Created \(record.createdAt.formatted(date: .abbreviated, time: .shortened))")
            Text("Modified \(record.modifiedAt.formatted(date: .abbreviated, time: .shortened))")
            if let trashed = record.trashedAt {
                let purgeDate = trashed.addingTimeInterval(VaultPayload.trashRetention)
                Text("Deleted \(trashed.formatted(date: .abbreviated, time: .shortened)). Removed permanently on \(purgeDate.formatted(date: .abbreviated, time: .omitted)).")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    struct Row: Identifiable {
        let id: String
        let label: String
        let value: String
        let kind: FieldKind
    }

    private func fieldRows(_ template: RecordTemplate) -> [Row] {
        var rows: [Row] = []
        for field in template.fields {
            let value = record.value(field.id)
            if !value.isEmpty { rows.append(Row(id: field.id, label: field.label, value: value, kind: field.kind)) }
        }
        // Fields from a newer template version: unknown meaning, so shown as secret.
        for id in record.unknownFieldIDs {
            let value = record.value(id)
            if !value.isEmpty { rows.append(Row(id: "unknown-\(id)", label: id, value: value, kind: .password)) }
        }
        for custom in record.customFields where !custom.value.isEmpty {
            rows.append(Row(id: custom.id.uuidString, label: custom.label.isEmpty ? "Field" : custom.label, value: custom.value, kind: custom.kind))
        }
        return rows
    }
}

/// One read-only field with reveal / copy / open actions.
struct FieldRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let label: String
    let value: String
    let kind: FieldKind
    @State private var revealed = false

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
                }
                if kind == .url, let url = normalizedURL {
                    iconButton("arrow.up.forward.square", help: "Open in browser") { openURL(url) }
                }
                iconButton("doc.on.doc", help: "Copy \(label)") { model.copy(copyValue, label: label) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.copy(copyValue, label: label) }
    }

    private var copyValue: String { kind == .cardNumber ? value.filter(\.isNumber) : value }

    @ViewBuilder
    private var valueText: some View {
        if kind.isConcealed && !revealed {
            Text(Formatting.maskedValue(value, kind: kind))
                .font(.body.monospaced())
                .accessibilityLabel("\(label), hidden")
        } else if kind.isConcealed {
            // No text selection: copying must go through the managed clipboard (auto-clear).
            Text(Formatting.displayValue(value, kind: kind))
                .font(.body.monospaced())
        } else if kind == .multiline {
            Text(value)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(Formatting.displayValue(value, kind: kind))
                .textSelection(.enabled)
        }
    }

    private var normalizedURL: URL? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: withScheme), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return url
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
