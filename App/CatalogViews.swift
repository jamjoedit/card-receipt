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
                    Text("No catalogues yet. Use the catalogue button next to a drive in Backup Drives.")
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
                EmptyStateView(icon: "externaldrive.badge.magnifyingglass", title: "Drive Catalogues",
                               text: "Pick a catalogue to browse a drive, even when it's unplugged, or search every catalogue at the top right.")
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search all catalogues")
        .alert(store.message ?? "", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        }
    }

    func isMounted(_ drive: String) -> Bool { cardsW.drives.contains { $0.name == drive } }

    @ViewBuilder func menu(for c: CatalogInfo) -> some View {
        Button("Update Catalogue Now") { store.catalog([c.header.drive]) }
            .disabled(!isMounted(c.header.drive) || store.isBusy(c.header.drive))
        Button("Export as CSV…") { store.exportCSV(c) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        Divider()
        Button("Move Catalogue to Trash", role: .destructive) { store.trash(c) }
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
                if info.header.incomplete {
                    Text("May be missing folders: update it").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                        .help("Made by an older version that could skip folders. It's redone automatically when the drive is plugged in.")
                }
            }
        }
        .padding(.vertical, 2)
        .help(mounted ? "Plugged in" : "Not plugged in: browsing the saved catalogue")
    }
}

/// One row of the folder being browsed.
struct CatalogRow: Identifiable {
    var id: Int
    var name: String
    var path: String
    var isDir: Bool
    var size: Int64
    var files: Int
    var modified: Date
    /// For the dropdown view: what's inside this folder, built only when it's opened.
    var catalog: LoadedCatalog?
    var sort: [KeyPathComparator<CatalogRow>] = []
    var kids: [CatalogRow]? {
        guard isDir, let c = catalog, let inside = c.children[path], !inside.isEmpty else { return nil }
        return CatalogRow.rows(c, inside, sort: sort)
    }

    static func rows(_ c: LoadedCatalog, _ idx: [Int], sort: [KeyPathComparator<CatalogRow>]) -> [CatalogRow] {
        idx.map { i in
            CatalogRow(id: i, name: c.name(i), path: c.paths[i], isDir: c.isDir[i],
                       size: c.isDir[i] ? (c.folderBytes[c.paths[i]] ?? 0) : c.sizes[i],
                       files: c.isDir[i] ? (c.folderFiles[c.paths[i]] ?? 0) : 1, modified: c.date(i),
                       catalog: c, sort: sort)
        }.sorted(using: sort)
    }
}

struct CatalogBrowserView: View {
    @EnvironmentObject var store: CatalogStore
    let info: CatalogInfo
    let mounted: Bool
    @State private var catalog: LoadedCatalog?
    @State private var failed = false
    @State private var sort = [KeyPathComparator(\CatalogRow.name, comparator: .localizedStandard)]
    @State private var picked = Set<Int>()
    /// true = folders open as dropdowns in place; false = double-click into each folder.
    @AppStorage("catalogueDropdowns") private var dropdowns = true

    var rows: [CatalogRow] {
        guard let c = catalog else { return [] }
        return CatalogRow.rows(c, c.children[store.browsePath] ?? [], sort: sort)
    }

    /// Row for a catalogue entry, wherever it is in the tree.
    func row(_ i: Int) -> CatalogRow? {
        guard let c = catalog, c.paths.indices.contains(i) else { return nil }
        return CatalogRow.rows(c, [i], sort: []).first
    }

    @TableColumnBuilder<CatalogRow, KeyPathComparator<CatalogRow>>
    var columns: some TableColumnContent<CatalogRow, KeyPathComparator<CatalogRow>> {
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

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) { breadcrumb; Spacer(minLength: 8); viewToggle }
            Divider()
            if let _ = catalog {
                Group {
                    if dropdowns {
                        Table(rows, children: \.kids, selection: $picked, sortOrder: $sort) { columns }
                    } else {
                        Table(rows, selection: $picked, sortOrder: $sort) { columns }
                    }
                }
                .contextMenu(forSelectionType: Int.self) { ids in
                    if let i = ids.first, let r = row(i) {
                        if r.isDir { Button("Open This Folder") { store.browsePath = r.path; picked = [] } }
                        Button("Show in Finder") { reveal(r.path) }.disabled(!mounted)
                        Button("Copy Path") { copy(r.path) }
                    }
                } primaryAction: { ids in
                    guard let i = ids.first, let r = row(i) else { return }
                    if r.isDir { store.browsePath = r.path; picked = [] } else if mounted { reveal(r.path) }
                }
            } else if failed {
                EmptyStateView(icon: "exclamationmark.triangle", title: "Couldn't read this catalogue",
                               text: "Try updating it with the drive plugged in.")
            } else {
                ProgressView("Opening catalogue…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .help(mounted ? "Catalogue this drive again" : "Plug the drive in to update its catalogue")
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

    var viewToggle: some View {
        Picker("View", selection: $dropdowns) {
            Label("Dropdowns", systemImage: "list.bullet.indent").tag(true)
            Label("Folders", systemImage: "folder").tag(false)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("Dropdowns: open folders in place with the arrows. Folders: double-click into each folder.")
        .padding(.trailing, 14)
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
                Text(searching ? "Searching \(store.catalogs.count) catalogues…"
                     : total == 0 ? "Nothing called “\(query)” in any catalogue."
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
                    Button("Show in Catalogue") { onBrowse(h) }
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
                Image(systemName: "clock").foregroundStyle(.secondary).help("Waiting to catalogue \(drive)")
            } else {
                Menu {
                    Button("Catalogue \(drive) Now") { store.catalog([drive]) }.disabled(!mounted)
                    Button("Browse Catalogue") { CatalogWindow.show(selecting: drive) }.disabled(latest == nil)
                } label: {
                    Image(systemName: latest == nil ? "list.bullet.rectangle" : "list.bullet.rectangle.fill")
                        .foregroundStyle(latest == nil ? Color.secondary : Color.accentColor)
                } primaryAction: {
                    if mounted { store.catalog([drive]) } else { CatalogWindow.show(selecting: drive) }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(latest.map { "Catalogued \($0.header.scannedDate.formatted(.relative(presentation: .named))). Click to catalogue again." }
                      ?? (mounted ? "Catalogue this drive: save a list of every folder and file on it" : "No catalogue of this drive"))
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
                    Text("Catalogue drives after each check").font(.callout)
                    Text("Updates the ticked drives' catalogues in the background. Saved in \(store.destinationLabel).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch).controlSize(.small)
            Button { CatalogWindow.show() } label: {
                Label("Browse & Search Catalogues…", systemImage: "externaldrive.badge.magnifyingglass")
            }
            .buttonStyle(.link).font(.callout)
        }
    }
}

// MARK: - "Drive Catalogues" section in a project

struct ProjectCataloguesView: View {
    @EnvironmentObject var store: CatalogStore
    @EnvironmentObject var cardsW: CardWatcher
    @EnvironmentObject var lib: Library
    let project: Project
    @AppStorage("projectCataloguesOpen") private var open = true

    /// Catalogues saved in this project or its subfolders ("No project" ones for Unfiled).
    var items: [CatalogInfo] {
        if project.isUnfiled { return store.catalogs.filter { $0.project == "No project" } }
        let base = project.url.standardizedFileURL.path + "/"
        return store.catalogs.filter { $0.url.standardizedFileURL.path.hasPrefix(base) }
            .sorted { $0.header.drive.localizedStandardCompare($1.header.drive) == .orderedAscending }
    }

    /// Subfolder the catalogue belongs to, relative to this project ("" = the project itself).
    func whereLabel(_ c: CatalogInfo) -> String {
        guard !project.isUnfiled else { return "" }
        let own = lib.label(for: project)
        return c.project == own ? "" : String(c.project.dropFirst(own.count + 3))
    }

    var body: some View {
        let list = items
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                            .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.secondary)
                        Image(systemName: "list.bullet.rectangle.fill").foregroundStyle(Color.accentColor)
                        Text("DRIVE CATALOGUES").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        Text("\(list.count)").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        Spacer()
                        Button("Browse All") { CatalogWindow.show() }.buttonStyle(.link).font(.caption)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(list) { c in row(c) }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 8)
                    }
                    .frame(maxHeight: min(CGFloat(list.count) * 46 + 10, 190))
                }
                Divider()
            }
        }
    }

    func row(_ c: CatalogInfo) -> some View {
        let mounted = cardsW.drives.contains { $0.name == c.header.drive }
        let sub = whereLabel(c)
        return Button { CatalogWindow.show(catalog: c.url) } label: {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.fill").font(.title3)
                    .foregroundStyle(mounted ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(c.header.drive).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        if c.header.incomplete {
                            Text("MAY BE MISSING FOLDERS").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.orange)
                                .help("Made by an older version that could skip folders. It's redone automatically when the drive is plugged in.")
                        }
                    }
                    Text("\(c.header.files.formatted()) files · \(Fmt.bytes(c.header.bytes)) · catalogued \(c.header.scannedDate.formatted(.relative(presentation: .named)))"
                         + (sub.isEmpty ? "" : " · \(sub)"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if store.scanning[c.header.drive] != nil { ProgressView().controlSize(.mini) }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 5).padding(.horizontal, 8)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
        }
        .buttonStyle(.plain)
        .help("Open \(c.header.drive)'s catalogue" + (mounted ? "" : " (drive not plugged in)"))
        .contextMenu {
            Button("Open Catalogue") { CatalogWindow.show(catalog: c.url) }
            Button("Update Catalogue Now") { store.catalog([c.header.drive]) }
                .disabled(!mounted || store.isBusy(c.header.drive))
            Button("Export as CSV…") { store.exportCSV(c) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        }
    }
}

// MARK: - "Drive Catalogues" in the Projects sidebar

/// A row of the Projects tree: a project/subfolder, or a project's "Drive Catalogues".
struct SidebarNode: Identifiable, Hashable {
    var id: String
    var project: Project?
    var cataloguesOf: Project?
    var children: [SidebarNode]?

    static let prefix = "drive-catalogues:"
    static func cataloguesID(_ p: Project?) -> String { prefix + (p?.url.path ?? "") }
    static func isCatalogues(_ id: String) -> Bool { id.hasPrefix(prefix) }
    @MainActor static func project(for id: String, in lib: Library) -> Project? {
        let path = String(id.dropFirst(prefix.count))
        return path.isEmpty ? nil : lib.projects.first { $0.url.path == path }
    }

    /// Top-level projects get a "Drive Catalogues" entry after their subfolders.
    static func make(_ p: Project, top: Bool) -> SidebarNode {
        var kids = p.children.map { make($0, top: false) }
        if top { kids.append(SidebarNode(id: cataloguesID(p), project: nil, cataloguesOf: p, children: nil)) }
        return SidebarNode(id: p.id, project: p, cataloguesOf: nil, children: kids.isEmpty ? nil : kids)
    }
}

struct CataloguesSidebarRow: View {
    @EnvironmentObject var store: CatalogStore
    let project: Project?
    var body: some View {
        let list = store.catalogues(of: project)
        let busy = list.contains { store.scanning[$0.header.drive] != nil }
        HStack(spacing: 8) {
            Image(systemName: list.isEmpty ? "list.bullet.rectangle" : "list.bullet.rectangle.fill")
                .foregroundStyle(list.isEmpty ? Color.secondary : Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Drive Catalogues").lineLimit(1)
                Text(list.isEmpty ? "None yet" : "\(list.count) drive\(list.count == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if busy { ProgressView().controlSize(.mini) }
            if list.contains(where: { $0.header.incomplete }) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                    .help("A catalogue may be missing folders: it's redone when the drive is plugged in")
            }
        }
    }
}

/// Middle column when a project's "Drive Catalogues" is picked: its drives; the browser opens on the right.
struct ProjectDrivesView: View {
    @EnvironmentObject var store: CatalogStore
    @EnvironmentObject var cardsW: CardWatcher
    let project: Project?

    var body: some View {
        let list = store.catalogues(of: project)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(project?.name ?? "Other").font(.caption).foregroundStyle(.secondary)
                Text("Drive Catalogues").font(.title2.bold())
                HStack(spacing: 14) {
                    Stat(value: "\(list.count)", label: "drives")
                    Stat(value: list.reduce(0) { $0 + $1.header.files }.formatted(), label: "files")
                    Stat(value: Fmt.bytes(list.reduce(0) { $0 + $1.header.bytes }), label: "catalogued")
                }
                HStack {
                    Menu {
                        let mounted = cardsW.drives.map(\.name)
                        if mounted.isEmpty { Text("No drives plugged in") }
                        ForEach(mounted, id: \.self) { d in
                            Button(d) { store.catalog([d], into: project) }.disabled(store.isBusy(d))
                        }
                        if mounted.count > 1 {
                            Divider()
                            Button("All Plugged-in Drives") { store.catalog(mounted, into: project) }
                        }
                    } label: { Label("Catalogue a Drive", systemImage: "plus") }
                    .fixedSize()
                    .help("Save a list of every folder and file on a drive into this project")
                    Spacer()
                    Button("Search All…") { CatalogWindow.show() }.buttonStyle(.link)
                }
            }
            .padding(14)
            Divider()
            if list.isEmpty {
                EmptyStateView(icon: "externaldrive.badge.plus", title: "No drives catalogued yet",
                               text: "Use “Catalogue a Drive” above, or the catalogue icon next to a drive in Backup Drives while this project is active.")
            } else {
                List(selection: $store.selection) {
                    ForEach(list) { c in
                        CatalogListRow(info: c, mounted: cardsW.drives.contains { $0.name == c.header.drive })
                            .tag(c.url)
                            .contextMenu {
                                Button("Update Catalogue Now") { store.catalog([c.header.drive], into: project) }
                                    .disabled(!cardsW.drives.contains { $0.name == c.header.drive } || store.isBusy(c.header.drive))
                                Button("Export as CSV…") { store.exportCSV(c) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
                                Divider()
                                Button("Move Catalogue to Trash", role: .destructive) { store.trash(c) }
                            }
                    }
                }
                .listStyle(.inset)
            }
        }
        .onAppear {
            if store.selection.map({ s in !list.contains { $0.url == s } }) ?? true { store.selection = list.first?.url }
        }
        .onChange(of: project?.id) { _, _ in store.selection = store.catalogues(of: project).first?.url }
    }
}
