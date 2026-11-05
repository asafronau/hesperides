import Foundation
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Identifies a secret this app put on the clipboard, and when it should be gone.
public struct ClipboardMarker: Equatable, Sendable {
    public var id: UUID
    public var expiresAt: Date

    public init(id: UUID = UUID(), expiresAt: Date) {
        self.id = id
        self.expiresAt = expiresAt
    }
}

/// The system clipboard, behind a protocol so tests can use a fake.
public protocol Pasteboard: AnyObject {
    /// Changes whenever anything is written to the clipboard, by any app.
    var changeCount: Int { get }
    /// Writes a secret: kept out of clipboard history and off the user's other devices where
    /// the platform allows, and tagged with `marker` (or expiring at its time, on iOS).
    func writeSecret(_ value: String, marker: ClipboardMarker)
    /// The marker of the current contents, if they are a secret written by this app and the
    /// platform keeps markers (macOS). Never reads the contents themselves.
    var currentMarker: ClipboardMarker? { get }
    func clear()
}

/// Copies secrets so they expire, and clears them only if the clipboard still holds our
/// value (DESIGN.md §6).
final class Clipboard {
    private let pasteboard: any Pasteboard
    private let sleep: @Sendable (Duration) async throws -> Void
    private var clearTask: Task<Void, Never>?
    /// The pasteboard's change count right after our copy, and the marker we wrote with it.
    /// If both differ, someone else has copied since and their content is left alone.
    private var ourChangeCount: Int?
    private var ourMarker: ClipboardMarker?

    init(pasteboard: any Pasteboard, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.pasteboard = pasteboard
        self.sleep = sleep
    }

    func copy(_ value: String, clearAfter seconds: Int, now: Date = Date()) {
        let marker = ClipboardMarker(expiresAt: now.addingTimeInterval(TimeInterval(seconds)))
        pasteboard.writeSecret(value, marker: marker)
        ourChangeCount = pasteboard.changeCount
        ourMarker = marker

        clearTask?.cancel()
        let sleep = sleep
        clearTask = Task { [weak self] in
            try? await sleep(.seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.clearIfOurs()
        }
    }

    func clearIfOurs() {
        clearTask?.cancel()
        defer { (ourChangeCount, ourMarker) = (nil, nil) }
        guard let ours = ourChangeCount else { return }
        // The marker also catches a clipboard manager that rewrote our item (new change count).
        if pasteboard.changeCount == ours || (ourMarker != nil && pasteboard.currentMarker?.id == ourMarker?.id) {
            pasteboard.clear()
        }
    }

    /// Clears a secret this app left on the clipboard past its expiry, e.g. because the app
    /// was killed before it could clear it. Called at launch and whenever the app is activated.
    func clearExpired(now: Date = Date()) {
        if let marker = pasteboard.currentMarker, marker.expiresAt <= now { pasteboard.clear() }
    }
}

/// The real clipboard.
public final class SystemPasteboard: Pasteboard {
    #if canImport(AppKit)
    private let pasteboard: NSPasteboard

    /// `pasteboard` is the general one except in tests, which use a private named one.
    public init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    private static let markerType = NSPasteboard.PasteboardType("org.hesperides.secret-marker")

    public var changeCount: Int { pasteboard.changeCount }

    public func writeSecret(_ value: String, marker: ClipboardMarker) {
        // Current host only: not shared with the user's other devices via Universal Clipboard.
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        // nspasteboard.org conventions: clipboard managers skip concealed/transient items.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setString("\(marker.id.uuidString) \(Int64(marker.expiresAt.timeIntervalSince1970))", forType: Self.markerType)
        pasteboard.writeObjects([item])
    }

    public var currentMarker: ClipboardMarker? {
        // Check the types first: only our own items carry the marker, so the contents of
        // another app's copy are never read.
        guard pasteboard.types?.contains(Self.markerType) == true,
              let text = pasteboard.string(forType: Self.markerType)
        else { return nil }
        let parts = text.split(separator: " ")
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), let seconds = Int64(parts[1]) else { return nil }
        return ClipboardMarker(id: id, expiresAt: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    public func clear() { pasteboard.clearContents() }
    #elseif canImport(UIKit)
    public init() {}

    public var changeCount: Int { UIPasteboard.general.changeCount }

    public func writeSecret(_ value: String, marker: ClipboardMarker) {
        // Local-only (no Universal Clipboard) and expiring even if the app is killed.
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: value]],
            options: [.localOnly: true, .expirationDate: marker.expiresAt]
        )
    }

    /// iOS expires the item itself, so no marker is needed (and reading the clipboard could
    /// show the paste prompt).
    public var currentMarker: ClipboardMarker? { nil }

    public func clear() { UIPasteboard.general.items = [] }
    #endif
}
