import SwiftUI
import AppKit

// MARK: - Drive Catalogs window

struct CatalogsView: View {
    @EnvironmentObject var store: CatalogStore
    @EnvironmentObject var cardsW: CardWatcher
    @State private var query = ""

    private var groups: [(String, [CatalogInfo])] {
        Dictionary(grouping: store.catalogs, by: \.project).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selection) {
                if store.catalogs.isEmpty {
                    Text("No catalogs yet. Use the catalog button next to a drive in Backup Drives.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.0) { project, items in
                    Section(project) {
                        ForEach(items) { c in
                            CatalogListRow(info: c, mounted: isMounted(c.header.drive)).tag(c.url)
                                .contextMenu { menu(for: c) }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 270)
            .safeAreaInset(edge: .bottom) { scanFooter }
        } detail: {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                CatalogSearchView(query: query, isMounted: isMounted) { hit in
                    store.selection = hit.catalog
                    store.browsePath = hit.isDir ? hit.path : hit.folder
                    query = ""
                }
            } else if let sel = store.selection, let info = store.catalogs.first(where: { $0.url == sel }) {
                CatalogBrowserView(info: info, mounted: isMounted(info.header.drive))
                    .id(info.url.path + info.header.scanned)
            } else {
                EmptyStateView(icon: "externaldrive.badge.magnifyingglass", title: "Drive Catalogs",
                               text: "Pick a catalog to browse a drive, even when it's unplugged, or search every catalog at the top right.")
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search all catalogs")
        .alert(store.message ?? "", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        }
    }

    func isMounted(_ drive: String) -> Bool { cardsW.drives.contains { $0.name == drive } }

    @ViewBuilder func menu(for c: CatalogInfo) -> some View {
        Button("Update Catalog Now") { store.catalog([c.header.drive]) }
            .disabled(!isMounted(c.header.drive) || store.isBusy(c.header.drive))
        Button("Export as CSV…") { store.exportCSV(c) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        Divider()
        Button("Move Catalog to Trash", role: .destructive) { store.trash(c) }
    }

    @ViewBuilder var scanFooter: some View {
        if !store.scanning.isEmpty || !store.queued.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(store.scanning.keys.sorted(), id: \.self) { d in
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("\(d): \((store.scanning[d] ?? 0).formatted()) items").font(.caption).lineLimit(1)
                    }
                }
                if !store.queued.isEmpty {
                    Text("Next: \(store.queued.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Button("Stop") { store.cancelAll() }.controlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
    }
}

struct CatalogListRow: View {
    let info: CatalogInfo
    let mounted: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive.fill").foregroundStyle(mounted ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.header.drive).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text("\(info.header.files.formatted()) files · \(Fmt.bytes(info.header.bytes))")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Catalogued \(info.header.scannedDate.formatted(.relative(presentation: .named)))")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .help(mounted ? "Plugged in" : "Not plugged in: browsing the saved catalog")
    }
}

/// One row of the folder being browsed.
struct CatalogRow: Identifiable, Hashable {
    var id: Int
    var name: String
    var path: String
    var isDir: Bool
    var size: Int64
    var files: Int
    var modified: Date
}

struct CatalogBrowserView: View {
    @EnvironmentObject var store: CatalogStore
    let info: CatalogInfo
    let mounted: Bool
    @State private var catalog: LoadedCatalog?
    @State private var failed = false
    @State private var sort = [KeyPathComparator(\CatalogRow.name, comparator: .localizedStandard)]
    @State private var picked = Set<Int>()

    var rows: [CatalogRow] {
        guard let c = catalog else { return [] }
        let r = (c.children[store.browsePath] ?? []).map { i in
            CatalogRow(id: i, name: c.name(i), path: c.paths[i], isDir: c.isDir[i],
                       size: c.isDir[i] ? (c.folderBytes[c.paths[i]] ?? 0) : c.sizes[i],
                       files: c.isDir[i] ? (c.folderFiles[c.paths[i]] ?? 0) : 1, modified: c.date(i))
        }
        return r.sorted(using: sort)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            breadcrumb
            Divider()
            if let _ = catalog {
                Table(rows, selection: $picked, sortOrder: $sort) {
                    TableColumn("Name", value: \.name, comparator: .localizedStandard) { r in
                        Label(r.name, systemImage: r.isDir ? "folder.fill" : "doc")
                            .labelStyle(CatalogIconLabel(isDir: r.isDir))
                    }
                    TableColumn("Size", value: \.size) { r in
                        Text(Fmt.bytes(r.size)).monospacedDigit().foregroundStyle(.secondary)
                    }.width(min: 70, ideal: 90)
                    TableColumn("Files", value: \.files) { r in
                        Text(r.isDir ? r.files.formatted() : "").monospacedDigit().foregroundStyle(.secondary)
                    }.width(min: 50, ideal: 70)
                    TableColumn("Modified", value: \.modified) { r in
                        Text(r.modified.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }.width(min: 120, ideal: 150)
                }
                .contextMenu(forSelectionType: Int.self) { ids in
                    if let i = ids.first, let r = rows.first(where: { $0.id == i }) {
                        if r.isDir { Button("Open") { store.browsePath = r.path } }
                        Button("Show in Finder") { reveal(r.path) }.disabled(!mounted)
                        Button("Copy Path") { copy(r.path) }
                    }
                } primaryAction: { ids in
                    guard let i = ids.first, let r = rows.first(where: { $0.id == i }) else { return }
                    if r.isDir { store.browsePath = r.path; picked = [] } else if mounted { reveal(r.path) }
                }
            } else if failed {
                EmptyStateView(icon: "exclamationmark.triangle", title: "Couldn't read this catalog",
                               text: "Try updating it with the drive plugged in.")
            } else {
                ProgressView("Opening catalog…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: info.url) {
            let c = await CatalogCache.shared.get(info.url)
            catalog = c; failed = c == nil
        }
    }

    var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(info.header.drive).font(.title2.bold())
                Text("Catalogued \(info.header.scannedDate.formatted(date: .abbreviated, time: .shortened))"
                     + (info.header.mac.map { " on \($0)" } ?? "") + (mounted ? " · plugged in" : " · not plugged in"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Stat(value: info.header.files.formatted(), label: "files")
            Stat(value: info.header.folders.formatted(), label: "folders")
            Stat(value: Fmt.bytes(info.header.bytes), label: "of files")
            if info.header.capacity > 0 { Stat(value: Fmt.bytes(info.header.free), label: "free") }
            Spacer()
            Button { store.catalog([info.header.drive]) } label: { Label("Update", systemImage: "arrow.clockwise") }
                .disabled(!mounted || store.isBusy(info.header.drive))
                .help(mounted ? "Catalog this drive again" : "Plug the drive in to update its catalog")
            Button { store.exportCSV(info) } label: { Label("Export CSV…", systemImage: "square.and.arrow.up") }
        }
        .padding(14)
    }

    var breadcrumb: some View {
        let parts = store.browsePath.isEmpty ? [] : store.browsePath.components(separatedBy: "/")
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button(info.header.drive) { store.browsePath = "" }.buttonStyle(.link)
                ForEach(parts.indices, id: \.self) { i in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    Button(parts[i]) { store.browsePath = parts[...i].joined(separator: "/") }
                        .buttonStyle(.link).disabled(i == parts.count - 1)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
        }
    }

    func reveal(_ path: String) {
        let url = URL(fileURLWithPath: "/Volumes").appendingPathComponent(info.header.drive).appendingPathComponent(path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("/Volumes/\(info.header.drive)/\(path)", forType: .string)
    }
}

struct CatalogIconLabel: LabelStyle {
    let isDir: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(isDir ? Color.accentColor : Color.secondary).frame(width: 16)
            configuration.title.lineLimit(1).truncationMode(.middle)
        }
    }
}

struct CatalogSearchView: View {
    @EnvironmentObject var store: CatalogStore
    let query: String
    let isMounted: (String) -> Bool
    let onBrowse: (CatalogHit) -> Void
    @State private var hits: [CatalogHit] = []
    @State private var total = 0
    @State private var searching = true
    @State private var picked = Set<String>()
    @State private var sort = [KeyPathComparator(\CatalogHit.name, comparator: .localizedStandard)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if searching { ProgressView().controlSize(.small) }
                Text(searching ? "Searching \(store.catalogs.count) catalogs…"
                     : total == 0 ? "Nothing called “\(query)” in any catalog."
                     : "\(total.formatted()) found on \(Set(hits.map(\.drive)).count) drive(s)"
                        + (total > hits.count ? " · showing the first \(hits.count.formatted())" : ""))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            Table(hits.sorted(using: sort), selection: $picked, sortOrder: $sort) {
                TableColumn("Name", value: \.name, comparator: .localizedStandard) { h in
                    Label(h.name, systemImage: h.isDir ? "folder.fill" : "doc").labelStyle(CatalogIconLabel(isDir: h.isDir))
                }
                TableColumn("Drive", value: \.drive) { h in
                    HStack(spacing: 4) {
                        Circle().fill(isMounted(h.drive) ? passGreen : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                        Text(h.drive).lineLimit(1)
                    }
                }.width(min: 100, ideal: 160)
                TableColumn("Folder", value: \.folder) { h in
                    Text(h.folder.isEmpty ? "(top of drive)" : h.folder).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head).help(h.folder)
                }
                TableColumn("Size", value: \.size) { h in
                    Text(Fmt.bytes(h.size)).monospacedDigit().foregroundStyle(.secondary)
                }.width(min: 70, ideal: 85)
                TableColumn("Modified", value: \.modified) { h in
                    Text(h.modified.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                }.width(min: 110, ideal: 140)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let h = hits.first(where: { ids.contains($0.id) }) {
                    Button("Show in Catalog") { onBrowse(h) }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: "/Volumes/\(h.drive)/\(h.path)")])
                    }.disabled(!isMounted(h.drive))
                }
            } primaryAction: { ids in
                if let h = hits.first(where: { ids.contains($0.id) }) { onBrowse(h) }
            }
        }
        .task(id: query) {
            searching = true
            try? await Task.sleep(nanoseconds: 250_000_000)   // wait for typing to pause
            if Task.isCancelled { return }
            let q = query.trimmingCharacters(in: .whitespaces)
            let r = await store.search(q)
            if Task.isCancelled { return }
            hits = r.hits; total = r.total; searching = false
        }
    }
}

// MARK: - Sidebar controls (Backup Drives panel)

/// The catalog button on a drive row: shows progress while scanning, otherwise catalogs the drive.
struct DriveCatalogButton: View {
    @EnvironmentObject var store: CatalogStore
    let drive: String
    let mounted: Bool
    var body: some View {
        let latest = store.latest(for: drive)
        Group {
            if let n = store.scanning[drive] {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text(n.formatted(.number.notation(.compactName))).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .help("Cataloguing \(drive)…")
            } else if store.queued.contains(drive) {
                Image(systemName: "clock").foregroundStyle(.secondary).help("Waiting to catalog \(drive)")
            } else {
                Menu {
                    Button("Catalog \(drive) Now") { store.catalog([drive]) }.disabled(!mounted)
                    Button("Browse Catalog") { CatalogWindow.show(selecting: drive) }.disabled(latest == nil)
                } label: {
                    Image(systemName: latest == nil ? "list.bullet.rectangle" : "list.bullet.rectangle.fill")
                        .foregroundStyle(latest == nil ? Color.secondary : Color.accentColor)
                } primaryAction: {
                    if mounted { store.catalog([drive]) } else { CatalogWindow.show(selecting: drive) }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(latest.map { "Catalogued \($0.header.scannedDate.formatted(.relative(presentation: .named))). Click to catalog again." }
                      ?? (mounted ? "Catalog this drive: save a list of every folder and file on it" : "No catalog of this drive"))
            }
        }
    }
}

struct CatalogSidebarControls: View {
    @EnvironmentObject var store: CatalogStore
    @EnvironmentObject var lib: Library
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 2)
            Toggle(isOn: $store.autoCatalog) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Catalog drives after each check").font(.callout)
                    Text("Updates the ticked drives' catalogs in the background. Saved in \(store.destinationLabel).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            Button { CatalogWindow.show() } label: {
                Label("Browse & Search Catalogs…", systemImage: "externaldrive.badge.magnifyingglass")
            }
            .buttonStyle(.link).font(.callout)
        }
    }
}
