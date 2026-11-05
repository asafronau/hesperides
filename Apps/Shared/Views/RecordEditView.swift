import AppCore
import SwiftUI
import VaultCore

struct RecordEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: AppModel.EditSession
    @State private var draft: Record
    @State private var generatorTarget: GeneratorTarget?
    @State private var confirmDiscard = false
    @State private var confirmOverwrite = false
    @State private var saveError: String?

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
    private var canSave: Bool { !draft.normalizedForSave().title.isEmpty }

    var body: some View {
        let template = draft.template
        Form {
            Section {
                HStack(spacing: 12) {
                    TemplateIcon(template: template, size: 32)
                    TextField("Title", text: $draft.title, prompt: Text("Title (required)"))
                        .accessibilityIdentifier(AccessibilityID.editTitle)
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
                    // Fields from a newer template version: unknown meaning, so treated as secret.
                    ForEach(draft.unknownFieldIDs, id: \.self) { id in
                        FieldEditor(label: id, kind: Record.unknownFieldKind, text: templateBinding(id))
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
            onConfirm: { save() }
        )
        .macSheetSize(minWidth: 520, minHeight: 560, idealHeight: 700)
        .interactiveDismissDisabled(hasChanges)
        // Typing in the sheet counts as activity for auto-lock (on iOS the keyboard's touches
        // are not seen by the app's window).
        .onChange(of: draft) { model.noteActivity() }
        .confirmationDialog("This item was changed on another device or by an import while you were editing.", isPresented: $confirmOverwrite, titleVisibility: .visible) {
            Button("Save My Version", role: .destructive) { save(overwrite: true) }
            Button("Discard My Changes") { dismiss() }
        }
        .confirmationDialog("Discard changes?", isPresented: $confirmDiscard) {
            Button("Discard Changes", role: .destructive) { dismiss() }
        }
        .errorAlert($saveError)
        .appAlert(model)
        .sheet(item: $generatorTarget) { target in
            GeneratorSheet(mode: .pick { password in apply(password, to: target.field) }, options: model.settings.generator)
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

    /// Saves through the model, which decides between saved, unchanged and conflict. On
    /// failure the sheet stays open with the draft, and shows the error.
    private func save(overwrite: Bool = false) {
        guard canSave else { return }
        do {
            switch try model.save(draft, in: session, overwrite: overwrite) {
            case .saved, .unchanged: dismiss()
            case .conflict: confirmOverwrite = true
            }
        } catch {
            saveError = error.localizedDescription
        }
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
    /// Shows a generator button for password fields when set.
    var onGenerate: (() -> Void)?
    @State private var revealed = false
    @Environment(\.isScreenCaptured) private var isScreenCaptured

    var body: some View {
        switch kind {
        case .multiline:
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .font(.body)
                    .writingToolsBehavior(.disabled)  // notes often hold recovery codes
                    .padding(.horizontal, -5)  // the text view's line padding; aligns text with the label
                    .frame(minHeight: 70)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel(label)
            }
        case _ where kind.isConcealed:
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
                    .keyboard(kind == .password ? .ascii : .numbers)
                    .writingToolsBehavior(.disabled)
                    .formEntry(label)
                    Button {
                        revealed.toggle()
                    } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealed ? "Hide" : "Reveal")
                    .accessibilityLabel(revealed ? "Hide \(label)" : "Reveal \(label)")
                    .disabled(isScreenCaptured)
                    .onChange(of: isScreenCaptured, initial: true) { if isScreenCaptured { revealed = false } }
                    if kind == .password, let onGenerate {
                        Button(action: onGenerate) {
                            Image(systemName: "wand.and.stars")
                        }
                        .buttonStyle(.borderless)
                        .help("Generate password")
                        .accessibilityLabel("Generate password")
                    }
                }
                if kind == .cardNumber, CardNumber.looksMistyped(text) {
                    Text("This card number doesn't pass the checksum. Double-check it.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        case .monthYear:
            TextField(label, text: $text, prompt: Text("MM/YY"))
                .keyboard(.numbersAndPunctuation)
        case .url:
            TextField(label, text: $text, prompt: Text("https://"))
                .plainEntry()
                .keyboard(.url)
        case .email:
            TextField(label, text: $text)
                .plainEntry()
                .keyboard(.email)
        default:
            TextField(label, text: $text)
                .plainEntry()
        }
    }
}
