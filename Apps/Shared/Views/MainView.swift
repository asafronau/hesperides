import SwiftUI
import VaultCore

enum SidebarItem: Hashable {
    case all
    case favorites
    case template(String)
    case trash

    var title: String {
        switch self {
        case .all: "All Items"
        case .favorites: "Favorites"
        case .template(let id): Templates.template(for: id).pluralName
        case .trash: "Recently Deleted"
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var sidebar: SidebarItem? = .all
    @State private var selection: UUID?
    @State private var search = ""
    @State private var compactColumn = NavigationSplitViewColumn.content

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            SidebarView(selection: $sidebar)
                .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } content: {
            RecordListView(filter: sidebar ?? .all, search: search, selection: $selection)
                .searchable(text: $search, prompt: "Search")
                .toolbar { MainToolbar() }
                .navigationSplitViewColumnWidth(min: 240, ideal: 290)
        } detail: {
            if let id = selection, let record = model.payload?.record(id), !record.isTombstone {
                RecordDetailView(record: record)
                    .id(record.id)
            } else {
                ContentUnavailableView("No Selection", systemImage: "lock.shield", description: Text("Select an item to see its details."))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.isReadOnly {
                Label("This vault was created by a newer version of Hesperides and is open read-only.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.yellow.opacity(0.2))
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast { ToastView(message: toast) }
        }
        .animation(.snappy, value: model.toast)
        .sheet(item: $model.editing) { session in
            RecordEditView(session: session)
        }
        .sheet(isPresented: $model.showGenerator) {
            GeneratorSheet(mode: .standalone)
        }
        .sheet(isPresented: $model.showSync) {
            SyncView()
        }
        #if os(iOS)
        .sheet(isPresented: $model.showSettings) {
            SettingsView()
        }
        #endif
        .onChange(of: model.lastCreatedID) { _, id in
            guard let id else { return }
            if case .trash = sidebar ?? .all { sidebar = .all }
            search = ""
            selection = id
        }
    }
}

/// App-level actions, shown above the item list.
struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach(Templates.all) { template in
                    Button {
                        model.newRecord(template: template)
                    } label: {
                        Label(template.name, systemImage: template.icon)
                    }
                }
            } label: {
                Label("New Item", systemImage: "plus")
            }
            .disabled(model.isReadOnly)
            .help("New item")
        }
        #if os(macOS)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.showGenerator = true } label: {
                Label("Password Generator", systemImage: "wand.and.stars")
            }
            .help("Password generator")
            Button { model.showSync = true } label: {
                Label("Sync", systemImage: "arrow.triangle.2.circlepath")
            }
            .help("Sync with your other devices")
            Button { model.lock() } label: {
                Label("Lock", systemImage: "lock")
            }
            .help("Lock (⌘L)")
        }
        #else
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { model.showGenerator = true } label: {
                    Label("Password Generator", systemImage: "wand.and.stars")
                }
                Button { model.showSync = true } label: {
                    Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                }
                Button { model.showSettings = true } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { model.lock() } label: {
                Label("Lock", systemImage: "lock")
            }
        }
        #endif
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    var body: some View {
        let payload = model.payload
        List(selection: $selection) {
            Section {
                row(.all, icon: "tray.full", count: payload?.activeRecords.count)
                row(.favorites, icon: "star", count: payload?.activeRecords.filter(\.favorite).count)
            }
            Section("Types") {
                ForEach(Templates.all) { template in
                    row(.template(template.id), icon: template.icon,
                        count: payload?.activeRecords.filter { $0.templateID == template.id }.count)
                }
                let known = Set(Templates.all.map(\.id))
                let unknown = Set(payload?.activeRecords.map(\.templateID) ?? []).subtracting(known).sorted()
                ForEach(unknown, id: \.self) { id in
                    row(.template(id), icon: Templates.template(for: id).icon,
                        count: payload?.activeRecords.filter { $0.templateID == id }.count)
                }
            }
            Section {
                row(.trash, icon: "trash", count: payload?.trashedRecords.count)
            }
        }
    }

    private func row(_ item: SidebarItem, icon: String, count: Int?) -> some View {
        Label(item.title, systemImage: icon)
            .badge(count ?? 0)
            .tag(item)
    }
}

struct RecordListView: View {
    @Environment(AppModel.self) private var model
    let filter: SidebarItem
    let search: String
    @Binding var selection: UUID?
    @State private var confirmEmptyTrash = false

    private var records: [Record] {
        guard let payload = model.payload else { return [] }
        let base: [Record] = switch filter {
        case .all: payload.activeRecords
        case .favorites: payload.activeRecords.filter(\.favorite)
        case .template(let id): payload.activeRecords.filter { $0.templateID == id }
        case .trash: payload.trashedRecords
        }
        return base
            .filter { $0.matches(search) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        let records = records
        List(selection: $selection) {
            ForEach(records) { record in
                RecordRow(record: record)
                    .tag(record.id)
                    .contextMenu { contextMenu(for: record) }
            }
        }
        .navigationTitle(filter.title)
        .overlay {
            if records.isEmpty {
                if !search.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else if filter == .trash {
                    ContentUnavailableView("No Recently Deleted Items", systemImage: "trash",
                                           description: Text("Deleted items stay here for 30 days."))
                } else {
                    ContentUnavailableView("No Items", systemImage: "tray",
                                           description: Text("Use + to add a login, card, password or note."))
                }
            }
        }
        .toolbar {
            if filter == .trash && !records.isEmpty {
                ToolbarItem {
                    Button("Empty", role: .destructive) { confirmEmptyTrash = true }
                        .help("Permanently delete all items in Recently Deleted")
                }
            }
        }
        .confirmationDialog("Permanently delete all items in Recently Deleted?", isPresented: $confirmEmptyTrash) {
            Button("Delete Permanently", role: .destructive) { model.emptyTrash() }
        } message: {
            Text("This cannot be undone.")
        }
        #if os(macOS)
        .onDeleteCommand {
            guard let id = selection, let record = model.payload?.record(id), record.isActive else { return }
            model.trash(id)
            selection = nil
        }
        #endif
    }

    @ViewBuilder
    private func contextMenu(for record: Record) -> some View {
        if record.isTrashed {
            Button("Restore") { model.restore(record.id) }
            Button("Delete Permanently", role: .destructive) { model.purge(record.id) }
        } else {
            Button(record.favorite ? "Remove from Favorites" : "Add to Favorites") { model.toggleFavorite(record.id) }
            Button("Edit") { model.edit(record) }
            Divider()
            Button("Delete", role: .destructive) {
                model.trash(record.id)
                if selection == record.id { selection = nil }
            }
        }
    }
}

struct RecordRow: View {
    let record: Record

    var body: some View {
        HStack(spacing: 10) {
            TemplateIcon(template: record.template)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title.isEmpty ? "Untitled" : record.title)
                    .lineLimit(1)
                let subtitle = Formatting.subtitle(for: record)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if record.favorite {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .accessibilityLabel("Favorite")
            }
        }
        .padding(.vertical, 2)
    }
}
