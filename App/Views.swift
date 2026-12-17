import SwiftUI
import AppKit

let passGreen = Color(red: 0.12, green: 0.62, blue: 0.33)
let failRed = Color(red: 0.84, green: 0.18, blue: 0.18)
let warnOrange = Color(red: 0.93, green: 0.52, blue: 0.10)

// MARK: - Main window

struct ContentView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var runner: CheckRunner
    @EnvironmentObject var cardsW: CardWatcher
    @EnvironmentObject var catalogStore: CatalogStore
    @ObservedObject private var shortcut = AppState.shared.shortcut
    @AppStorage("drivesCollapsed") private var drivesCollapsed = false
    @AppStorage("customCollapsed") private var customCollapsed = false
    @State private var topHeight: CGFloat = 400
    @AppStorage("customFolder") private var customFolder = ""
    private var customSummary: String {
        customFolder.isEmpty ? "No folder chosen" : (customFolder as NSString).lastPathComponent
    }
    @State private var showNew = false
    @State private var search = ""
    @State private var screenOK = CGPreflightScreenCaptureAccess()
    @State private var testResult: String?

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 260, ideal: 290)
        } content: {
            Group {
                if let id = lib.selectedProjectID, SidebarNode.isCatalogues(id) {
                    ProjectDrivesView(project: SidebarNode.project(for: id, in: lib))
                } else if let p = lib.selectedProject {
                    ProjectReceiptsView(project: p, search: $search)
                } else {
                    EmptyStateView(icon: "film.stack", title: "No project selected",
                                   text: "Create a project for each job. Each day's receipts are saved in a dated folder inside it.")
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let res = runner.result { ResultDock(result: res).id(res.id) }
            }
            .navigationSplitViewColumnWidth(min: 320, ideal: 380)
        } detail: {
            if let id = lib.selectedProjectID, SidebarNode.isCatalogues(id) {
                if let sel = catalogStore.selection, let info = catalogStore.catalogs.first(where: { $0.url == sel }) {
                    CatalogBrowserView(info: info, mounted: cardsW.drives.contains { $0.name == info.header.drive })
                        .id(info.url.path + info.header.scanned)
                } else {
                    EmptyStateView(icon: "externaldrive.badge.magnifyingglass", title: "No drive selected",
                                   text: "Pick a drive to browse its catalogue, even when it's unplugged.")
                }
            } else if let r = lib.selectedReceipt {
                ReceiptDetailView(receipt: r)
            } else {
                EmptyStateView(icon: "doc.text.magnifyingglass", title: "No receipt selected",
                               text: "Press \(shortcut.display) while ParaShoot's “You are good to go” box is up.")
            }
        }
        .sheet(isPresented: $showNew) { NewProjectSheet() }
        .sheet(item: $lib.newSubfolderParent) { parent in NewSubfolderSheet(parent: parent) }
        .sheet(item: $lib.moveDayFor) { r in MoveToDaySheet(receipt: r) }
        .sheet(item: $cardsW.chooserFor) { c in
            FolderChooserSheet(card: c).environmentObject(cardsW).environmentObject(runner)
        }
        .alert("Move this receipt to the Trash?", isPresented: Binding(
            get: { lib.askDeleteReceipt != nil }, set: { if !$0 { lib.askDeleteReceipt = nil } }),
            presenting: lib.askDeleteReceipt) { r in
            Button("Move to Trash", role: .destructive) {
                do { try lib.trash(r) } catch { lib.errorMessage = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { r in
            Text("\(r.record.card) (\(r.record.verdict), \(Fmt.full.string(from: r.date))). Its text receipt, data file and screenshot go to the Trash, so you can put them back from there.")
        }
        .alert(lib.askDeleteFolder.map { deleteTitle($0).replacingOccurrences(of: "…", with: "?") } ?? "Delete?", isPresented: Binding(
            get: { lib.askDeleteFolder != nil }, set: { if !$0 { lib.askDeleteFolder = nil } }),
            presenting: lib.askDeleteFolder) { f in
            Button("Move to Trash", role: .destructive) {
                do { try lib.trash(folder: f) } catch { lib.errorMessage = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { f in
            Text(f.isUnfiled
                 ? "All \(f.cardCount) unfiled receipts go to the Trash, so you can put them back from there."
                 : "“\(lib.label(for: f))” and everything in it (\(f.cardCount) receipts, \(f.children.count) subfolders) go to the Trash, so you can put them back from there.")
        }
        .alert("Couldn't do that", isPresented: Binding(
            get: { lib.errorMessage != nil }, set: { if !$0 { lib.errorMessage = nil } })) {
            Button("OK") {}
        } message: { Text(lib.errorMessage ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            lib.reload()
            screenOK = CGPreflightScreenCaptureAccess()
        }
        .frame(minWidth: 980, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
    }

    private var drivesSummary: String {
        let missing = cardsW.missingDrives
        if !missing.isEmpty { return "Not found: " + missing.map(CardWatcher.displayName).joined(separator: ", ") }
        return cardsW.requiredDrives.isEmpty ? "None ticked yet" : cardsW.requiredDrives.map(CardWatcher.displayName).joined(separator: ", ")
    }

    var sidebar: some View {
        VStack(spacing: 10) {
            // Cards, custom location and drives scroll when the window is too short for them, so
            // the sidebar never grows taller than the window (which pushed everything off screen).
            ScrollView(.vertical) {
                    VStack(spacing: 10) {
                        UpdateBanner()
                        SidebarPanel(title: "CARDS", icon: "sdcard") {
                            Button { cardsW.refresh() } label: { Image(systemName: "arrow.clockwise") }
                                .buttonStyle(.borderless).help("Look for cards again")
                        } content: {
                            Button { runner.start() } label: {
                                HStack {
                                    Image(systemName: "checkmark.seal.fill").font(.title2)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(runner.busy ? "Checking…" : "Check Card").font(.headline)
                                        Text("\(shortcut.display) from anywhere").font(.caption).opacity(0.85)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 10).padding(.horizontal, 12)
                                .foregroundStyle(.white)
                                .background(RoundedRectangle(cornerRadius: 9).fill(passGreen.gradient))
                            }
                            .buttonStyle(.plain)
                            .disabled(runner.busy)
                            InsertedCardsView()
                        }

                        SidebarPanel(title: "CHECK CUSTOM LOCATION", icon: "folder.badge.questionmark",
                                     collapsed: $customCollapsed, summary: customSummary) {
                            EmptyView()
                        } content: {
                            CustomLocationView()
                        }

                        SidebarPanel(title: "BACKUP DRIVES", icon: "externaldrive", collapsed: $drivesCollapsed,
                                     summary: drivesSummary) {
                            Text("\(cardsW.requiredDrives.count) ticked")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(cardsW.missingDrives.isEmpty ? Color.secondary : failRed)
                        } content: {
                            BackupDrivesView()
                        }
                    }
                    .background(GeometryReader { g in
                        Color.clear
                            .onAppear { topHeight = g.size.height }
                            .onChange(of: g.size.height) { _, h in topHeight = h }
                    })
                }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: topHeight)
            .layoutPriority(1)

            SidebarPanel(title: "PROJECTS", icon: "film.stack") {
                Button { showNew = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).help("New Project")
            } content: {
                List(selection: $lib.selectedProjectID) {
                    OutlineGroup(lib.projects.filter { !$0.isUnfiled }.map { SidebarNode.make($0, top: true) },
                                 children: \.children) { n in
                        if let p = n.project {
                            DropFolderRow(project: p, active: p.id == lib.activeProjectID).tag(n.id)
                        } else {
                            CataloguesSidebarRow(project: n.cataloguesOf).tag(n.id)
                        }
                    }
                    if let u = lib.projects.first(where: { $0.isUnfiled }) {
                        Section("Other") {
                            DropFolderRow(project: u, active: false).tag(u.id)
                            if !catalogStore.catalogues(of: nil).isEmpty {
                                CataloguesSidebarRow(project: nil).tag(SidebarNode.cataloguesID(nil))
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, -8)
                .frame(minHeight: 230, maxHeight: .infinity)
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("NEW RECEIPTS SAVE TO").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            Text(lib.rootPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            Text(ReceiptsLocation.kind(of: lib.rootPath))
                            Divider()
                            Button("Change Receipts Folder…") { ReceiptsLocation.choose(lib) }
                            Button("Show Receipts Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([lib.rootURL]) }
                        } label: { Image(systemName: "folder.badge.gearshape") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("Where this Mac keeps projects and receipts")
                    }
                    Text(lib.label(for: lib.activeProject) + " › today")
                        .font(.callout.bold()).foregroundStyle(lib.activeProject == nil ? .orange : passGreen)
                        .lineLimit(2)
                }
                Button { showNew = true } label: { Label("New Project", systemImage: "plus.circle.fill") }
                    .buttonStyle(.borderless)
            }
            .frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                if !screenOK {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Screenshots are off", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout.bold()).foregroundStyle(.orange)
                        Text("Allow Card Receipt in Screen & System Audio Recording, then reopen the app.")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(4)
                        HStack {
                            Button("Open Settings") { openScreenRecordingSettings() }.controlSize(.small)
                            Button("Reopen App") { relaunchApp() }.controlSize(.small)
                        }
                        Button("Test Screenshot") {
                            Task { let r = await testScreenshot(); testResult = r.message; screenOK = r.ok }
                        }.controlSize(.small)
                        if let t = testResult {
                            Text(t).font(.caption2).foregroundStyle(.secondary).lineLimit(4)
                        }
                    }
                    .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
    }
}

/// Takes a real screenshot and reports what happened (also written to ~/Library/Logs/CardReceipt.log).
@MainActor
func testScreenshot() async -> (ok: Bool, message: String) {
    let preflight = CGPreflightScreenCaptureAccess()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("CardReceipt-test-\(UUID().uuidString).png")
    _ = await CheckRunner.run("/usr/sbin/screencapture", ["-x", url.path])
    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    var windowsSeen = 0
    if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
        // Without permission macOS hides other apps' window names from us.
        windowsSeen = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) != getpid() && $0[kCGWindowName as String] != nil }.count
    }
    try? FileManager.default.removeItem(at: url)
    let ok = preflight && size > 0
    let msg = ok
        ? "Screenshot works (\(size / 1024) KB captured)."
        : "Screenshot NOT allowed yet. Permission check: \(preflight ? "yes" : "no"), file: \(size > 0 ? "\(size / 1024) KB" : "none"), other windows visible: \(windowsSeen)."
    appLog("Test screenshot: preflight=\(preflight) size=\(size) windowsSeen=\(windowsSeen) app=\(Bundle.main.bundlePath)")
    return (ok, msg)
}

func appLog(_ line: String) {
    let url = URL(fileURLWithPath: NSString(string: "~/Library/Logs/CardReceipt.log").expandingTildeInPath)
    let entry = "\(Fmt.iso.string(from: Date()))  \(line)\n"
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(Data(entry.utf8)); try? h.close()
    } else {
        try? entry.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// macOS only applies a new Screen Recording permission after the app restarts.
func relaunchApp() {
    let path = Bundle.main.bundlePath
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
    try? p.run()
    NSApp.terminate(nil)
}

func openScreenRecordingSettings() {
    CGRequestScreenCaptureAccess()
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
        NSWorkspace.shared.open(url)
    }
}

struct EmptyStateView: View {
    let icon: String, title: String, text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(.tertiary)
            Text(title).font(.title3.bold())
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 300)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ProjectRow: View {
    @EnvironmentObject var lib: Library
    let project: Project
    let active: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: project.isUnfiled ? "tray"
                  : project.isSubfolder ? (active ? "folder.fill" : "folder")
                  : (active ? "film.stack.fill" : "film.stack"))
                .foregroundStyle(active ? passGreen : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name).lineLimit(1)
                Text("\(project.cardCount) cards · \(project.dayNames.count) days")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if active {
                Text("ACTIVE").font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(passGreen.opacity(0.2)))
                    .foregroundStyle(passGreen)
            }
            if project.failCount > 0 {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(failRed).font(.caption)
            }
        }
        .contextMenu {
            if !project.isUnfiled {
                Button("Save New Receipts Here") { lib.activeProjectID = project.id }
                Button("New Subfolder…") { lib.newSubfolderParent = project }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }
            Divider()
            Button(deleteTitle(project), role: .destructive) { lib.askDeleteFolder = project }
        }
    }
}

// MARK: - Project (days + receipts)

struct ProjectReceiptsView: View {
    @EnvironmentObject var lib: Library
    let project: Project
    @Binding var search: String
    @AppStorage("receiptFilter") private var filter = "all"   // all / passed / failed

    /// Receipts from this folder and its subfolders, grouped by date (newest first).
    var filteredDays: [Day] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        var byDay: [String: [Receipt]] = [:]
        for f in project.allFolders {
            for d in f.days {
                for r in d.receipts {
                    if filter == "passed" && !r.record.ok { continue }
                    if filter == "failed" && r.record.ok { continue }
                    if q.isEmpty || r.record.card.lowercased().contains(q) || r.record.verdict.lowercased() == q
                        || r.record.found_on.joined(separator: " ").lowercased().contains(q)
                        || subfolderLabel(r).lowercased().contains(q) {
                        byDay[d.name, default: []].append(r)
                    }
                }
            }
        }
        return byDay.keys.sorted(by: >).map { name in
            Day(name: name, url: project.url.appendingPathComponent(name), receipts: byDay[name]!.sorted { $0.date > $1.date })
        }
    }

    /// Which subfolder (under this one) a receipt lives in, or "" if directly here.
    func subfolderLabel(_ r: Receipt) -> String {
        let base = project.url.standardizedFileURL.pathComponents
        let parts = r.dayURL.deletingLastPathComponent().standardizedFileURL.pathComponents
        return parts.count > base.count ? parts[base.count...].joined(separator: " › ") : ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        if project.isSubfolder {
                            Text(lib.label(for: project).components(separatedBy: " › ").dropLast().joined(separator: " › "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(project.name).font(.title2.bold()).lineLimit(1)
                    }
                    Spacer()
                    if !project.isUnfiled {
                        if lib.activeProjectID == project.id {
                            Label("Saving here", systemImage: "checkmark.circle.fill").font(.caption.bold()).foregroundStyle(passGreen)
                        } else {
                            Button("Save Here") { lib.activeProjectID = project.id }.controlSize(.small)
                                .help("Save new receipts into this folder")
                        }
                        Menu {
                            Button("New Subfolder…") { lib.newSubfolderParent = project }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }
                            Divider()
                            Button(deleteTitle(project), role: .destructive) { lib.askDeleteFolder = project }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                    Button { lib.askDeleteFolder = project } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help(deleteTitle(project))
                        .disabled(project.isUnfiled && project.receipts.isEmpty)
                }
                if !project.notes.isEmpty {
                    Text(project.notes).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 14) {
                    Stat(value: "\(project.cardCount)", label: "cards")
                    Stat(value: "\(project.dayNames.count)", label: "days")
                    Stat(value: Fmt.bytes(project.totalBytes), label: "verified")
                    if project.failCount > 0 { Stat(value: "\(project.failCount)", label: "failed", color: failRed) }
                }
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search card, drive or FAIL", text: $search).textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.quaternary))
                Picker("Show", selection: $filter) {
                    Text("All \(project.cardCount)").tag("all")
                    Text("Completed \(project.cardCount - project.failCount)").tag("passed")
                    Text("Failed \(project.failCount)").tag("failed")
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            .padding(14)

            Divider()
            ProjectCataloguesView(project: project)

            if !project.receipts.isEmpty && filteredDays.isEmpty {
                EmptyStateView(icon: filter == "failed" ? "checkmark.seal" : "line.3.horizontal.decrease.circle",
                               title: filter == "failed" ? "No failed cards here" : "Nothing matches",
                               text: filter == "all" ? "Try a different search." : "Switch to All to see every receipt in this folder.")
            } else if project.receipts.isEmpty {
                EmptyStateView(icon: "calendar.badge.plus", title: "No receipts yet",
                               text: lib.activeProjectID == project.id
                               ? "The next card you check is saved here, in today's folder."
                               : "Click “Save Here” to save new receipts into this folder.")
            } else {
                List(selection: $lib.selectedReceiptID) {
                    ForEach(filteredDays) { day in
                        Section {
                            ForEach(day.receipts) { r in
                                ReceiptRow(receipt: r, folder: subfolderLabel(r)).tag(r.id)
                                    .draggable(r.id) {
                                        Label(r.record.card, systemImage: r.record.ok ? "checkmark.seal.fill" : "xmark.octagon.fill")
                                            .padding(6).background(RoundedRectangle(cornerRadius: 6).fill(.background))
                                    }
                                    .contextMenu {
                                        MoveMenu(receipt: r)
                                        Divider()
                                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.txtURL]) }
                                        Divider()
                                        Button("Move Receipt to Trash…", role: .destructive) { lib.askDeleteReceipt = r }
                                    }
                            }
                        } header: {
                            DayHeaderDrop(day: day.name) {
                                Text(Fmt.dayTitle(day.name))
                                Spacer()
                                let fails = day.receipts.filter { !$0.record.ok }.count
                                Text(fails > 0 ? "\(day.receipts.count) cards · \(fails) failed" : "\(day.receipts.count) cards")
                                    .foregroundStyle(fails > 0 ? failRed : .secondary)
                            }
                            .contextMenu {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.url]) }
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .onDeleteCommand { if let r = lib.selectedReceipt { lib.askDeleteReceipt = r } }
            }
        }
    }
}

struct Stat: View {
    let value: String, label: String
    var color: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(color)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct ReceiptRow: View {
    let receipt: Receipt
    var folder: String = ""
    var body: some View {
        let r = receipt.record
        HStack(spacing: 10) {
            Image(systemName: r.ok ? "checkmark.seal.fill" : "xmark.octagon.fill")
                .font(.title3).foregroundStyle(r.passedWithWarnings ? warnOrange : r.ok ? passGreen : failRed)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if r.isFolder { Image(systemName: "folder.fill").font(.caption).foregroundStyle(.secondary) }
                    Text(r.card).font(.system(.body, design: .monospaced).bold()).lineLimit(1).truncationMode(.middle)
                }
                Text("\(Fmt.time.string(from: receipt.date)) · \(r.files) files · \(Fmt.bytes(r.bytes))")
                    .font(.caption).foregroundStyle(.secondary)
                if !folder.isEmpty {
                    Label(folder, systemImage: "folder").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Text("\(r.found_on.count) drives").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Receipt detail

struct ReceiptDetailView: View {
    @EnvironmentObject var lib: Library
    let receipt: Receipt
    var body: some View {
        let r = receipt.record
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VerdictHeader(record: r, date: receipt.date, compact: false)
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                HStack {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([receipt.txtURL]) } label: {
                        Label("Show in Finder", systemImage: "folder")
                    }
                    Button { NSWorkspace.shared.open(receipt.txtURL) } label: {
                        Label("Open Text Receipt", systemImage: "doc.text")
                    }
                    Spacer()
                    Button(role: .destructive) { lib.askDeleteReceipt = receipt } label: {
                        Label("Delete…", systemImage: "trash")
                    }
                }

                if r.isPartial { PartialNote(record: r) }

                if !r.problems.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(r.problems.prefix(40).enumerated()), id: \.offset) { _, p in
                                Label(p, systemImage: "exclamationmark.triangle.fill")
                                    .font(.callout).foregroundStyle(failRed).textSelection(.enabled)
                            }
                            if r.problems.count > 40 { Text("…and \(r.problems.count - 40) more (see text receipt)").font(.caption) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    } label: { Text("Problems").font(.headline) }
                }

                GroupBox {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        InfoRow(r.isFolder ? "Folder" : "Card", r.card)
                        if let src = r.source { InfoRow("Location", src) }
                        InfoRow("Checked", Fmt.full.string(from: receipt.date))
                        if !r.project.isEmpty { InfoRow("Project", r.project) }
                        if r.isPartial { InfoRow("Folders", "Only " + (r.folders ?? []).joined(separator: ", ")) }
                        let clips = r.clipNames
                        if clips.count == 1 {
                            InfoRow("Clip", clips[0])
                        } else if let first = clips.first, let last = clips.last {
                            InfoRow("First clip", first)
                            InfoRow("Last clip", last)
                            InfoRow("Clips", "\(clips.count)")
                        }
                        InfoRow("Files", "\(r.files)")
                        InfoRow("Size", "\(Fmt.bytes(r.bytes))  (\(Fmt.exact(r.bytes)))")
                        if !r.format.isEmpty { InfoRow("Format", "\(r.format)  \(r.device)") }
                        if !r.card_uuid.isEmpty { InfoRow("Card ID", r.card_uuid) }
                        if !r.host.isEmpty { InfoRow("Mac", r.host) }
                        if r.existsOnly {
                            InfoRow("Check", "Files exist on each drive (not compared by checksum)")
                        } else {
                            InfoRow("Re-hashed", r.rehash ? "Yes, card re-read against MHL checksums" : "No (sizes + MHL listing)")
                        }
                    }
                    .padding(4)
                } label: { Text(r.isFolder ? "Custom location" : "Card").font(.headline) }

                if let drives = r.detail?.drives, !drives.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(drives) { d in DriveRow(drive: d, total: r.files, existsOnly: r.existsOnly) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    } label: { Text("Backups").font(.headline) }
                } else if !r.found_on.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(r.found_on, id: \.self) { d in
                                Label(d, systemImage: "checkmark.circle.fill").foregroundStyle(passGreen)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(4)
                    } label: { Text("Backups").font(.headline) }
                }

                if let files = r.detail?.card_files, !files.isEmpty {
                    GroupBox {
                        FileResultsView(record: r).padding(4)
                    } label: { Text(r.isFolder ? "Files in folder" : "Files on card").font(.headline) }
                }

                ForEach(receipt.screenshotURLs, id: \.self) { url in
                    GroupBox {
                        ScreenshotThumb(url: url)
                    } label: { Text("Screenshot").font(.headline) }
                }
            }
            .padding(20)
        }
    }
}

struct InfoRow: View {
    let label: String, value: String
    init(_ l: String, _ v: String) { label = l; value = v }
    var body: some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}

struct DriveRow: View {
    let drive: DriveResult
    let total: Int
    var existsOnly = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: drive.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.title3).foregroundStyle(drive.ok ? passGreen : failRed)
            VStack(alignment: .leading, spacing: 2) {
                Text(drive.drive).font(.headline)
                if let st = drive.status {
                    Text(st).font(.caption.bold()).foregroundStyle(failRed)
                } else {
                    Text(existsOnly ? "\(drive.matched)/\(total) files found (exists check, no checksums)"
                         : "\(drive.matched)/\(total) files match by name and exact size · \(drive.mhl_ok)/\(total) in MHL checksum list")
                        .font(.caption)
                    if let n = drive.exists_only?.count, n > 0 {
                        Text("\(n) found by name and size only (no checksum)").font(.caption).foregroundStyle(warnOrange)
                    }
                    if existsOnly && !drive.wrong_size.isEmpty {
                        Text("\(drive.wrong_size.count) found with a different size").font(.caption).foregroundStyle(.orange)
                    }
                }
                ForEach(Array(drive.rollFolders.enumerated()), id: \.offset) { i, f in
                    let src = drive.card_folders.flatMap { i < $0.count ? $0[i] : nil }
                    Text(f + (src.map { $0 == "(whole card)" ? "" : "   ← card folder \($0)" } ?? ""))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if !drive.copied_by.isEmpty {
                    Text("Copied by \(drive.copied_by)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Coloured banner used in the detail view and the pop-up.
struct VerdictHeader: View {
    let record: ReceiptRecord
    let date: Date
    var compact: Bool
    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: record.ok ? "checkmark.seal.fill" : "xmark.octagon.fill")
                .font(.system(size: compact ? 52 : 46, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.passedWithWarnings ? "BACKED UP · \(record.looseCount) WITHOUT CHECKSUM"
                     : record.existsOnly ? (record.ok ? "FILES FOUND" : "FILES MISSING")
                     : record.isFolder ? (record.ok ? "BACKED UP" : "NOT FULLY BACKED UP")
                     : record.ok ? (record.isPartial ? "CHOSEN FOLDERS OK" : "OK TO ERASE") : "DO NOT ERASE")
                    .font(.system(size: 13, weight: .heavy)).tracking(1.5).opacity(0.9)
                Text(record.card).font(.system(size: compact ? 30 : 28, weight: .bold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text("\(record.files) files · \(Fmt.bytes(record.bytes)) · \(Fmt.exact(record.bytes))")
                    .font(.callout.monospacedDigit()).opacity(0.9)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22).padding(.vertical, compact ? 22 : 18)
        .frame(maxWidth: .infinity)
        .background((record.passedWithWarnings ? warnOrange : record.ok ? passGreen : failRed).gradient)
    }
}

// MARK: - New project

struct NewProjectSheet: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var notes = ""
    @State private var makeActive = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Project").font(.title2.bold())
            Text("Receipts are saved as \(lib.rootURL.lastPathComponent) › Project › date.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Project name, e.g. CASTLE MAN - SERIES ONE", text: $name)
                .textFieldStyle(.roundedBorder)
            TextField("Notes (production, cameras, DIT…), optional", text: $notes, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder)
            Toggle("Make this the active project (new receipts save here)", isOn: $makeActive)
            if let error { Text(error).foregroundStyle(failRed).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    do { try lib.createProject(name: name, notes: notes, makeActive: makeActive); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

struct NewSubfolderSheet: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) var dismiss
    let parent: Project
    @State private var name = ""
    @State private var makeActive = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Subfolder").font(.title2.bold())
            Text("Inside \(lib.label(for: parent)). Receipts still go into a dated folder inside it.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("e.g. DAY 1, A CAM, 2ND UNIT", text: $name).textFieldStyle(.roundedBorder)
            Toggle("Save new receipts here", isOn: $makeActive)
            if let error { Text(error).foregroundStyle(failRed).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    do { try lib.createSubfolder(in: parent, name: name, makeActive: makeActive); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22).frame(width: 460)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var lib: Library
    @State private var screenOK = CGPreflightScreenCaptureAccess()
    @State private var settingsTest: String?
    var body: some View {
        Form {
            Section("Receipts folder") {
                ReceiptsLocationView()
            }
            Section("Checking") {
                Toggle("Re-hash the card against Silverstack's checksums (slower, needs xxhsum)", isOn: $lib.rehash)
                LabeledContent {
                    ShortcutRecorder()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check Card shortcut")
                        Text("Works from any app. Click the shortcut, then press the new keys.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            SilverstackSettings()
            UpdatesSettings()
            Section("Screenshots") {
                LabeledContent("Screen Recording", value: screenOK ? "Allowed" : "Not allowed")
                Button("Test Screenshot") {
                    Task { let r = await testScreenshot(); settingsTest = r.message; screenOK = r.ok }
                }
                if let t = settingsTest { Text(t).font(.callout).foregroundStyle(.secondary) }
                if !screenOK {
                    HStack {
                        Button("Allow…") { openScreenRecordingSettings() }
                        Button("Reopen App") { relaunchApp() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 700)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenOK = CGPreflightScreenCaptureAccess()
        }
    }
}

// MARK: - Moving receipts

/// A sidebar folder row that receipts can be dropped onto (keeps each receipt's day).
struct DropFolderRow: View {
    @EnvironmentObject var lib: Library
    let project: Project
    let active: Bool
    @State private var targeted = false
    var body: some View {
        ProjectRow(project: project, active: active)
            .contentShape(Rectangle())
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 6).fill(targeted ? Color.accentColor.opacity(0.25) : .clear))
            .dropDestination(for: String.self) { ids, _ in
                lib.moveDropped(ids, to: project)
            } isTargeted: { targeted = $0 }
    }
}

/// A day header in the receipts list that receipts can be dropped onto (keeps each receipt's folder).
struct DayHeaderDrop<Content: View>: View {
    @EnvironmentObject var lib: Library
    let day: String
    @ViewBuilder let content: () -> Content
    @State private var targeted = false
    var body: some View {
        HStack { content() }
            .padding(.vertical, 2).padding(.horizontal, 4)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 5).fill(targeted ? Color.accentColor.opacity(0.25) : .clear))
            .dropDestination(for: String.self) { ids, _ in
                lib.moveDropped(ids, day: day)
            } isTargeted: { targeted = $0 }
    }
}

/// Right-click "Move to" menu for a receipt.
struct MoveMenu: View {
    @EnvironmentObject var lib: Library
    let receipt: Receipt
    var body: some View {
        Menu("Move to Project or Folder") {
            ForEach(lib.allFolders.filter { !$0.isUnfiled }) { f in
                Button(lib.label(for: f)) { run { try lib.move(receipt, to: f) } }
                    .disabled(f.url.standardizedFileURL == lib.folder(of: receipt).standardizedFileURL)
            }
            Divider()
            Button("Unfiled") { run { try lib.move(receipt, to: Project(name: "Unfiled", url: lib.rootURL, notes: "",
                                                                       isUnfiled: true, days: [])) } }
                .disabled(lib.folder(of: receipt).standardizedFileURL == lib.rootURL.standardizedFileURL)
        }
        Button("Move to Day…") { lib.moveDayFor = receipt }
    }
    private func run(_ f: () throws -> Void) {
        do { try f() } catch { lib.errorMessage = error.localizedDescription }
    }
}

struct MoveToDaySheet: View {
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    let receipt: Receipt
    @State private var date = Date()
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Move \(receipt.record.card) to another day").font(.title3.bold())
            Text("Files it under that day's folder in the same project. The time the card was checked stays as it was.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DatePicker("Day", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Move") {
                    do { try lib.move(receipt, day: Fmt.dayFolder.string(from: date)) }
                    catch { lib.errorMessage = error.localizedDescription }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 340)
        .onAppear { date = Fmt.dayFolder.date(from: receipt.dayURL.lastPathComponent) ?? receipt.date }
    }
}

func deleteTitle(_ f: Project) -> String {
    f.isUnfiled ? "Delete All Unfiled Receipts…" : f.isSubfolder ? "Delete Folder…" : "Delete Project…"
}

// MARK: - Failed (red) and verified (green) files

struct FileResultsView: View {
    let record: ReceiptRecord
    var body: some View {
        let all = record.fileOutcomes
        let failed = all.filter { !$0.reasons.isEmpty }
        let loose = all.filter { $0.isLoose }
        let passed = all.filter { $0.reasons.isEmpty && !$0.isLoose }
        VStack(alignment: .leading, spacing: 12) {
            if !failed.isEmpty {
                OutcomeSection(title: "Failed", files: failed, color: failRed,
                               icon: "xmark.octagon.fill", expanded: true)
            }
            if !loose.isEmpty {
                OutcomeSection(title: "Found, no checksum", files: loose, color: warnOrange,
                               icon: "exclamationmark.triangle.fill", expanded: true,
                               note: "These are on the drive with the same name and size, but no Silverstack checksum list covers them, so they weren't verified byte for byte.")
            }
            if !passed.isEmpty {
                OutcomeSection(title: failed.isEmpty && loose.isEmpty ? "Verified" : "Verified (these are fine)", files: passed,
                               color: passGreen, icon: "checkmark.seal.fill", expanded: false)
            }
        }
    }
}

struct OutcomeSection: View {
    let title: String
    let files: [FileOutcome]
    let color: Color
    let icon: String
    let expanded: Bool
    var note: String? = nil
    var body: some View {
        let groups = groupByFolder(files)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(title.uppercased()).font(.system(size: 12, weight: .heavy)).tracking(0.8)
                Spacer()
                Text("\(files.count) file\(files.count == 1 ? "" : "s") · \(Fmt.bytes(files.reduce(0) { $0 + $1.size }))")
                    .font(.callout.monospacedDigit().bold())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(color.gradient))
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 2) {
                ForEach(groups) { g in FolderOutcomeRow(group: g, color: color, startExpanded: expanded) }
            }
            .padding(.horizontal, 6)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.35)))
    }
}

struct FolderOutcomeRow: View {
    let group: FolderOutcome
    let color: Color
    @State private var open: Bool
    init(group: FolderOutcome, color: Color, startExpanded: Bool) {
        self.group = group; self.color = color
        _open = State(initialValue: startExpanded)
    }
    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(group.files) { f in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text(f.name).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(Fmt.exact(f.size)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        ForEach(f.reasons, id: \.self) { r in
                            Text(r).font(.caption2.bold()).foregroundStyle(failRed)
                        }
                        if f.isLoose {
                            Text("Found by name and size on \(f.noChecksum.joined(separator: ", ")) (no checksum)")
                                .font(.caption2.bold()).foregroundStyle(warnOrange)
                        }
                        ForEach(f.notes, id: \.self) { n in
                            Text(n).font(.caption2).foregroundStyle(.orange)
                        }
                    }
                }
            }
            .textSelection(.enabled)
            .padding(.leading, 4).padding(.vertical, 4)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").foregroundStyle(color)
                Text(group.folder.isEmpty ? "(top level)" : group.folder)
                    .font(.callout).lineLimit(1).truncationMode(.head)
                    .help(group.folder)
                Spacer()
                Text("\(group.files.count)").font(.callout.monospacedDigit().bold()).foregroundStyle(color)
            }
        }
    }
}

