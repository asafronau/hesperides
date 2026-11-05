import Foundation
import VaultCore

/// A section of the sidebar, and which records it lists.
public enum SidebarItem: Hashable, Sendable {
    case all
    case favorites
    case template(String)
    case trash

    public var title: String {
        switch self {
        case .all: "All Items"
        case .favorites: "Favorites"
        case .template(let id): Templates.template(for: id).pluralName
        case .trash: "Recently Deleted"
        }
    }

    public func includes(_ record: Record) -> Bool {
        switch self {
        case .all: record.isActive
        case .favorites: record.isActive && record.favorite
        case .template(let id): record.isActive && record.templateID == id
        case .trash: record.isTrashed
        }
    }
}

extension VaultPayload {
    /// The records listed under `item` that match `search`, sorted by title the way Finder
    /// sorts names ("Item 2" before "Item 10", case-insensitive).
    public func records(in item: SidebarItem, matching search: String) -> [Record] {
        records
            .filter { item.includes($0) && $0.matches(search) }
            .sorted { a, b in
                switch a.title.localizedStandardCompare(b.title) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: a.id.uuidString < b.id.uuidString  // a stable order for equal titles
                }
            }
    }
}
