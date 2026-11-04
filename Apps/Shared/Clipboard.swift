import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Copies secrets so they expire, stay off clipboard history where possible, and are cleared
/// only if the clipboard still holds our value (DESIGN.md §6).
final class Clipboard {
    private var clearTask: Task<Void, Never>?
    /// The pasteboard's change count right after our copy; if it differs, someone else has
    /// copied since and their content is left alone.
    private var ourChangeCount: Int?

    func copy(_ value: String, clearAfter seconds: Int) {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        // nspasteboard.org conventions: clipboard managers skip concealed/transient items.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.writeObjects([item])
        ourChangeCount = pasteboard.changeCount
        #else
        // Local-only (no Universal Clipboard) and expiring even if the app is killed.
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: value]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(TimeInterval(seconds))]
        )
        ourChangeCount = UIPasteboard.general.changeCount
        #endif

        clearTask?.cancel()
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.clearIfOurs()
        }
    }

    func clearIfOurs() {
        clearTask?.cancel()
        defer { ourChangeCount = nil }
        guard let ours = ourChangeCount else { return }
        #if os(macOS)
        if NSPasteboard.general.changeCount == ours { NSPasteboard.general.clearContents() }
        #else
        if UIPasteboard.general.changeCount == ours { UIPasteboard.general.items = [] }
        #endif
    }
}
