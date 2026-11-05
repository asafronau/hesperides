import AppCore
import SwiftUI
import UniformTypeIdentifiers
import VaultCore

extension UTType {
    nonisolated static let hesperidesVault = UTType(exportedAs: "org.hesperides.vault", conformingTo: .data)
}

/// Reads a file the user picked. Files larger than any vault can be are refused before
/// they are read, so a huge file can't exhaust memory.
func readSecurityScoped(_ url: URL) throws -> Data {
    let accessing = url.startAccessingSecurityScopedResource()
    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
    if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > VaultRepository.maximumFileSize {
        throw VaultError.notAVault
    }
    return try Data(contentsOf: url)
}

/// An encrypted vault file for the file exporter.
nonisolated struct VaultDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.hesperidesVault]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BackupsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection: VaultRepository.Backup?
    @State private var confirming = false
    @State private var backups: [VaultRepository.Backup] = []
    @State private var error: String?

    var body: some View {
        List(selection: $selection) {
            Section {
                ForEach(backups) { backup in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(backup.date.formatted(date: .abbreviated, time: .standard))
                        if backup.isKept {
                            Text("Vault that was replaced").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(backup)
                }
            } footer: {
                Text("Encrypted copies made automatically on every save, plus copies of vaults that were replaced. Restoring replaces the current vault, which is kept as a backup first. A backup opens with the master password it had when it was made, or the current one if it was re-encrypted.")
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
        .overlay {
            if backups.isEmpty { ContentUnavailableView("No Backups Yet", systemImage: "clock.arrow.circlepath") }
        }
        .sheetChrome("Restore from Backup", onCancel: { dismiss() },
                     confirmTitle: "Restore", canConfirm: selection != nil) { confirming = true }
        .macSheetSize(width: 480, minHeight: 380)
        .onAppear { backups = model.repository.listBackups() }
        .confirmationDialog("Replace the current vault with this backup?", isPresented: $confirming) {
            Button("Restore", role: .destructive) {
                guard let selection else { return }
                do {
                    try model.restore(selection)
                    dismiss()
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
        .errorAlert($error)
    }
}
