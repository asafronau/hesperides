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
    #if os(macOS)
    private var ourChangeCount: Int?
    #endif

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
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: value]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(TimeInterval(seconds))]
        )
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
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        if let ours = ourChangeCount, pasteboard.changeCount == ours {
            pasteboard.clearContents()
        }
        ourChangeCount = nil
        #else
        // iOS clears expired items itself; nothing to do.
        #endif
    }
}
