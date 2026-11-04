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

    func includes(_ record: Record) -> Bool {
        switch self {
        case .all: record.isActive
        case .favorites: record.isActive && record.favorite
        case .template(let id): record.isActive && record.templateID == id
        case .trash: record.isTrashed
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
            if let toast = model.presentation.toast { ToastView(message: toast) }
        }
        .animation(.snappy, value: model.presentation.toast)
        .sheet(item: $model.presentation.editing) { session in
            RecordEditView(session: session)
        }
        .sheet(isPresented: $model.presentation.showGenerator) {
            GeneratorSheet(mode: .standalone, options: model.settings.generator)
        }
        .sheet(item: $model.presentation.syncSheet) { mode in
            SyncView(initialMode: mode)
        }
        #if os(iOS)
        .sheet(isPresented: $model.presentation.showSettings) {
            SettingsView()
        }
        #endif
        .onChange(of: model.lastCreatedID) { _, id in
            guard let id else { return }
            if sidebar == .trash { sidebar = .all }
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
        // Generator and Sync live at the bottom of the sidebar (and in the Vault menu).
        ToolbarItem(placement: .primaryAction) {
            Button { model.lock() } label: {
                Label("Lock", systemImage: "lock")
            }
            .help("Lock (⌘L)")
        }
        #else
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { model.presentation.showGenerator = true } label: {
                    Label("Password Generator", systemImage: "wand.and.stars")
                }
                Button { model.presentation.syncSheet = .sync } label: {
                    Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                }
                Button { model.presentation.showSettings = true } label: {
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
        let records = model.payload?.records ?? []
        let known = Set(Templates.all.map(\.id))
        let unknownTemplates = Set(records.filter(\.isActive).map(\.templateID)).subtracting(known).sorted()
        List(selection: $selection) {
            Section {
                row(.all, icon: "tray.full", records: records)
                row(.favorites, icon: "star", records: records)
            }
            Section("Types") {
                ForEach(Templates.all) { template in
                    row(.template(template.id), icon: template.icon, records: records)
                }
                ForEach(unknownTemplates, id: \.self) { id in
                    row(.template(id), icon: Templates.template(for: id).icon, records: records)
                }
            }
            Section {
                row(.trash, icon: "trash", records: records)
            }
        }
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Divider().padding(.bottom, 6)
                toolButton("Password Generator", icon: "wand.and.stars") { model.presentation.showGenerator = true }
                toolButton("Sync", icon: "arrow.triangle.2.circlepath") { model.presentation.syncSheet = .sync }
            }
            .padding([.horizontal, .bottom], 10)
        }
        #endif
    }

    #if os(macOS)
    private func toolButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
    #endif

    private func row(_ item: SidebarItem, icon: String, records: [Record]) -> some View {
        Label(item.title, systemImage: icon)
            .badge(records.count(where: item.includes))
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
        (model.payload?.records ?? [])
            .filter { filter.includes($0) && $0.matches(search) }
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
                                           description: Text("Deleted items stay here for \(VaultPayload.trashRetentionDays) days."))
                } else {
                    ContentUnavailableView("No Items", systemImage: "tray",
                                           description: Text("Use + to add a login, card, password or note."))
                }
            }
        }
        .toolbar {
            if filter == .trash && !records.isEmpty && !model.isReadOnly {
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
        if model.isReadOnly {
            EmptyView()
        } else if record.isTrashed {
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
                Text(record.displayTitle)
                    .lineLimit(1)
                let subtitle = record.listSubtitle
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
