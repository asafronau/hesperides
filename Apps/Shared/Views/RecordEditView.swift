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
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TemplateIcon(template: template, size: 32)
                Text(session.isNew ? "New \(template.name)" : "Edit \(template.name)")
                    .font(.title2.weight(.semibold))
                Spacer()
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 8)

            Form {
                Section {
                    TextField("Title", text: $draft.title, prompt: Text("Required"))
                    Toggle("Favorite", isOn: $draft.favorite)
                }

                if !template.fields.isEmpty {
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

                Section {
                    ForEach($draft.customFields) { $field in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 6) {
                                TextField("Label", text: $field.label, prompt: Text("Label"))
                                    .font(.callout.weight(.medium))
                                FieldEditor(
                                    label: field.kind.displayName,
                                    kind: field.kind,
                                    text: $field.value,
                                    onGenerate: { generatorTarget = GeneratorTarget(field: .custom(field.id)) }
                                )
                            }
                            Button(role: .destructive) {
                                draft.customFields.removeAll { $0.id == field.id }
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                            .help("Remove field")
                            .accessibilityLabel("Remove \(field.label.isEmpty ? "field" : field.label)")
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
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } header: {
                    Text("Custom Fields")
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    if hasChanges { confirmDiscard = true } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
            .padding(16)
        }
        .frame(minWidth: 480, idealWidth: 520, minHeight: 520, idealHeight: 620)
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
        case .template(let id): draft.fields[id] = password
        case .custom(let id):
            if let i = draft.customFields.firstIndex(where: { $0.id == id }) { draft.customFields[i].value = password }
        }
    }

    private func save() {
        guard canSave else { return }
        var record = draft
        record.title = record.title.trimmingCharacters(in: .whitespaces)
        // Drop empty values of known fields; keep unknown ones untouched.
        let known = Set(record.template.fields.map(\.id))
        record.fields = record.fields.filter { !known.contains($0.key) || !$0.value.isEmpty }
        if record.template.fields.contains(where: { $0.kind == .cardNumber }) {
            for field in record.template.fields where field.kind == .cardNumber {
                if let v = record.fields[field.id] { record.fields[field.id] = v.filter(\.isNumber) }
            }
        }
        model.saveRecord(record, isNew: session.isNew)
        dismiss()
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
                    .font(.body)
                    .frame(minHeight: 70)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel(label)
            }
        case .password, .pin, .cardNumber:
            HStack {
                Group {
                    if revealed {
                        TextField(label, text: $text)
                            .font(.body.monospaced())
                    } else {
                        SecureField(label, text: $text)
                    }
                }
                .textContentType(kind == .password ? .password : nil)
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
        case .monthYear:
            TextField(label, text: $text, prompt: Text("MM/YY"))
        case .url:
            TextField(label, text: $text, prompt: Text("https://"))
                .textContentType(.URL)
        case .email:
            TextField(label, text: $text)
                .textContentType(.emailAddress)
        default:
            TextField(label, text: $text)
        }
    }
}
