import SwiftUI
import VaultCore

struct RecordEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: AppModel.EditSession
    @State private var draft: Record
    @State private var generatorTarget: GeneratorTarget?
    @State private var confirmDiscard = false

    struct GeneratorTarget: Identifiable {
        enum Field { case template(String), custom(UUID) }
        let id = UUID()
        let field: Field
    }

    init(session: AppModel.EditSession) {
        self.session = session
        _draft = State(initialValue: session.record)
    }

    private var hasChanges: Bool { draft != session.record }
    private var canSave: Bool { !draft.title.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let template = draft.template
        Form {
            Section {
                HStack(spacing: 12) {
                    TemplateIcon(template: template, size: 32)
                    TextField("Title", text: $draft.title, prompt: Text("Title (required)"))
                        .font(.title3)
                }
                Toggle("Favorite", isOn: $draft.favorite)
            }

            if !template.fields.isEmpty || !draft.unknownFieldIDs.isEmpty {
                Section("Details") {
                    ForEach(template.fields) { field in
                        FieldEditor(
                            label: field.label,
                            kind: field.kind,
                            text: templateBinding(field.id),
                            onGenerate: { generatorTarget = GeneratorTarget(field: .template(field.id)) }
                        )
                    }
                    ForEach(draft.unknownFieldIDs, id: \.self) { id in
                        FieldEditor(label: id, kind: .text, text: templateBinding(id), onGenerate: {})
                    }
                }
            }

            Section("Custom Fields") {
                ForEach($draft.customFields) { $field in
                    CustomFieldEditor(field: $field) {
                        generatorTarget = GeneratorTarget(field: .custom(field.id))
                    } onRemove: {
                        draft.customFields.removeAll { $0.id == field.id }
                    }
                }
                Menu {
                    ForEach(FieldKind.customFieldKinds, id: \.self) { kind in
                        Button(kind.displayName) {
                            draft.customFields.append(CustomField(label: "", kind: kind))
                        }
                    }
                } label: {
                    Label("Add Field", systemImage: "plus.circle")
                }
            }
        }
        .formStyle(.grouped)
        .sheetChrome(
            session.isNew ? "New \(template.name)" : "Edit \(template.name)",
            onCancel: { if hasChanges { confirmDiscard = true } else { dismiss() } },
            confirmTitle: "Save",
            canConfirm: canSave,
            onConfirm: save
        )
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 520, idealHeight: 620)
        #endif
        .interactiveDismissDisabled(hasChanges)
        .confirmationDialog("Discard changes?", isPresented: $confirmDiscard) {
            Button("Discard Changes", role: .destructive) { dismiss() }
        }
        .sheet(item: $generatorTarget) { target in
            GeneratorSheet(mode: .pick { password in apply(password, to: target.field) })
        }
    }

    private func templateBinding(_ id: String) -> Binding<String> {
        Binding(
            get: { draft.fields[id] ?? "" },
            set: { draft.fields[id] = $0 }
        )
    }

    private func apply(_ password: String, to field: GeneratorTarget.Field) {
        switch field {
        case .template(let id):
            draft.fields[id] = password
        case .custom(let id):
            if let i = draft.customFields.firstIndex(where: { $0.id == id }) { draft.customFields[i].value = password }
        }
    }

    private func save() {
        guard canSave else { return }
        var record = draft
        record.title = record.title.trimmingCharacters(in: .whitespaces)
        let template = record.template
        let known = Set(template.fields.map(\.id))
        // Drop empty values of known fields; values of unknown fields are kept untouched.
        record.fields = record.fields.filter { !known.contains($0.key) || !$0.value.isEmpty }
        for field in template.fields where field.kind == .cardNumber {
            if let value = record.fields[field.id] { record.fields[field.id] = value.filter(\.isNumber) }
        }
        model.saveRecord(record, isNew: session.isNew)
        dismiss()
    }
}

private struct CustomFieldEditor: View {
    @Binding var field: CustomField
    let onGenerate: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Label", text: $field.label, prompt: Text("Label"))
                    .font(.callout.weight(.medium))
                FieldEditor(label: field.kind.displayName, kind: field.kind, text: $field.value, onGenerate: onGenerate)
            }
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("Remove field")
            .accessibilityLabel("Remove \(field.label.isEmpty ? "field" : field.label)")
        }
    }
}

/// Editor for one field value, adapted to its kind.
struct FieldEditor: View {
    let label: String
    let kind: FieldKind
    @Binding var text: String
    let onGenerate: () -> Void
    @State private var revealed = false

    var body: some View {
        switch kind {
        case .multiline:
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .frame(minHeight: 70)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel(label)
            }
        case .password, .pin, .cardNumber:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Group {
                        if revealed {
                            TextField(label, text: $text).font(.body.monospaced())
                        } else {
                            SecureField(label, text: $text)
                        }
                    }
                    .plainEntry()
                    #if os(iOS)
                    .keyboardType(kind == .password ? .asciiCapable : .numberPad)
                    #endif
                    Button {
                        revealed.toggle()
                    } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealed ? "Hide" : "Reveal")
                    .accessibilityLabel(revealed ? "Hide \(label)" : "Reveal \(label)")
                    if kind == .password {
                        Button(action: onGenerate) {
                            Image(systemName: "wand.and.stars")
                        }
                        .buttonStyle(.borderless)
                        .help("Generate password")
                        .accessibilityLabel("Generate password")
                    }
                }
                if kind == .cardNumber, text.filter(\.isNumber).count >= 12, !Formatting.luhnValid(text) {
                    Text("This card number doesn't pass the checksum. Double-check it.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        case .monthYear:
            TextField(label, text: $text, prompt: Text("MM/YY"))
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                #endif
        case .url:
            TextField(label, text: $text, prompt: Text("https://"))
                .plainEntry()
                #if os(iOS)
                .keyboardType(.URL)
                #endif
        case .email:
            TextField(label, text: $text)
                .plainEntry()
                #if os(iOS)
                .keyboardType(.emailAddress)
                #endif
        default:
            TextField(label, text: $text)
                .plainEntry()
        }
    }
}
