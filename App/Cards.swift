import SwiftUI
import AppKit

func bundledScriptPath() -> String {
    if let u = Bundle.main.url(forResource: "card_receipt", withExtension: "py") { return u.path }
    return Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("card_receipt.py").path
}

/// Keeps the list of inserted camera cards current, and which folders of each card to check.
@MainActor
final class CardWatcher: ObservableObject {
    @Published var cards: [CardInfo] = []
    /// Mounted volumes that aren't camera cards (possible backup drives).
    @Published var drives: [CardInfo] = []
    /// Drives every card must be backed up to. Remembered between launches.
    @Published var requiredDrives: [String] = UserDefaults.standard.stringArray(forKey: "requiredDrives") ?? [] {
        didSet { UserDefaults.standard.set(requiredDrives, forKey: "requiredDrives") }
    }
    /// Card name → card-relative folders to check. No entry = check the whole card.
    /// Cleared when the card is ejected, so the next card called "DJI" starts fresh.
    @Published var folderChoice: [String: [String]] = [:]
    @Published var chooserFor: CardInfo?
    private var refreshTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)   // let the mount settle
            if Task.isCancelled { return }
            await refreshNow()
        }
    }

    /// Re-reads mounted cards and drives right now (used before an automatic check).
    func refreshNow() async {
        let out = await CheckRunner.run("/usr/bin/python3", ["-I", bundledScriptPath(), "--list-volumes"])
        let line = out.split(separator: "\n").last.map(String.init) ?? "{}"
        guard let vols = try? JSONDecoder().decode(Volumes.self, from: Data(line.utf8)) else { return }
        let list = vols.cards
        cards = list
        drives = vols.drives
        let names = Set(list.map { $0.name })
        folderChoice = folderChoice.filter { names.contains($0.key) }
        AppState.shared.catalogs.redoIncomplete()   // a drive with an older catalogue may have just been plugged in
    }

    func folders(for card: String) -> [String] { folderChoice[card] ?? [] }

    /// Folders added as backup destinations (e.g. ~/Backups on this Mac), kept as paths with ~ for home.
    /// They are listed under Backup Drives and ticked like a drive. Only read, never written to.
    @Published var backupFolders: [String] = UserDefaults.standard.stringArray(forKey: "backupFolders") ?? [] {
        didSet { UserDefaults.standard.set(backupFolders, forKey: "backupFolders") }
    }
    static func isFolder(_ dest: String) -> Bool { dest.hasPrefix("/") || dest.hasPrefix("~") }
    static func folderExists(_ dest: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: NSString(string: dest).expandingTildeInPath, isDirectory: &dir) && dir.boolValue
    }
    /// The short name shown for a destination: a drive's name, or a folder's own name.
    static func displayName(_ dest: String) -> String {
        isFolder(dest) ? URL(fileURLWithPath: NSString(string: dest).expandingTildeInPath).lastPathComponent : dest
    }

    /// Asks for a folder and adds it as a backup destination, ticked.
    func addBackupFolder() {
        let p = NSOpenPanel()
        p.title = "Add a Backup Folder"
        p.message = "Choose a folder your cards are offloaded to, e.g. on this Mac. Card Receipt only reads it."
        p.prompt = "Add Folder"
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let url = p.url else { return }
        let path = url.standardizedFileURL.path
        if path.hasPrefix("/Volumes/"), path.split(separator: "/").count == 2 {
            // The top of a drive: that's the drive itself, ticked as usual.
            let name = url.lastPathComponent
            if !requiredDrives.contains(name) { requiredDrives.append(name) }
            return
        }
        let dest = NSString(string: path).abbreviatingWithTildeInPath
        if !backupFolders.contains(dest) { backupFolders.append(dest) }
        if !requiredDrives.contains(dest) { requiredDrives.append(dest) }
    }

    func removeBackupFolder(_ dest: String) {
        backupFolders.removeAll { $0 == dest }
        requiredDrives.removeAll { $0 == dest }
    }

    func isRequired(_ drive: String) -> Bool { requiredDrives.contains(drive) }
    func toggleDrive(_ drive: String) {
        if let i = requiredDrives.firstIndex(of: drive) { requiredDrives.remove(at: i) }
        else { requiredDrives.append(drive) }
    }
    /// Picked drives that aren't plugged in right now.
    var missingDrives: [String] {
        requiredDrives.filter { d in Self.isFolder(d) ? !Self.folderExists(d) : !drives.contains { $0.name == d } }
    }
    /// Ticked folders that were never added to the list (kept so they still show and can be unticked).
    var allBackupFolders: [String] { backupFolders + requiredDrives.filter { Self.isFolder($0) && !backupFolders.contains($0) } }

    func setFolders(_ f: [String]?, for card: String) {
        if let f, !f.isEmpty { folderChoice[card] = f } else { folderChoice[card] = nil }
    }
}

// MARK: - Folder tree of a card

struct CardFolder: Identifiable, Hashable {
    var id: String            // path relative to the card root
    var name: String
    var isFile: Bool
    var files: Int
    var bytes: Int64
    var newest: Date?
    var children: [CardFolder]
    var childrenOrNil: [CardFolder]? { children.isEmpty ? nil : children }
}

enum CardScan {
    /// Same junk the checker ignores.
    static func ignored(_ name: String) -> Bool {
        name.hasPrefix(".") || name == "ascmhl" || name.hasSuffix(".app") || name == "System Volume Information"
            || name == "$RECYCLE.BIN" || name == "Thumbs.db" || name == "desktop.ini"
    }

    /// Folders of the card, three levels deep for display; counts include everything below.
    nonisolated static func scan(_ root: URL) -> [CardFolder] {
        func node(_ url: URL, rel: String, depth: Int) -> CardFolder {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
            let items = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys)) ?? []
            var files = 0, bytes: Int64 = 0, newest: Date?
            var kids: [CardFolder] = []
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = item.lastPathComponent
                if ignored(name) { continue }
                let v = try? item.resourceValues(forKeys: Set(keys))
                let childRel = rel.isEmpty ? name : rel + "/" + name
                if v?.isDirectory == true && v?.isSymbolicLink != true {
                    let c = node(item, rel: childRel, depth: depth + 1)
                    files += c.files; bytes += c.bytes
                    if let d = c.newest, newest.map({ d > $0 }) ?? true { newest = d }
                    if depth < 3 { kids.append(c) }
                } else {
                    let size = Int64(v?.fileSize ?? 0)
                    let d = v?.contentModificationDate
                    files += 1; bytes += size
                    if let d, newest.map({ d > $0 }) ?? true { newest = d }
                    if depth == 0 {   // loose files at the top of the card can be picked too
                        kids.append(CardFolder(id: childRel, name: name, isFile: true, files: 1, bytes: size,
                                               newest: d, children: []))
                    }
                }
            }
            if depth >= 3 { kids = [] }
            return CardFolder(id: rel, name: url.lastPathComponent, isFile: false, files: files, bytes: bytes,
                              newest: newest, children: kids)
        }
        let top = node(root, rel: "", depth: 0)
        // Folders first, then loose files.
        return top.children.filter { !$0.isFile } + top.children.filter { $0.isFile }
    }
}

// MARK: - Folder chooser sheet

struct FolderChooserSheet: View {
    @EnvironmentObject var cardsW: CardWatcher
    @EnvironmentObject var runner: CheckRunner
    @Environment(\.dismiss) private var dismiss
    let card: CardInfo
    @State private var tree: [CardFolder]?
    @State private var selected: Set<String> = []

    private static let day: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy, HH:mm"; return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "sdcard.fill").font(.title).foregroundStyle(passGreen)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Which folders on \(card.name)?").font(.title3.bold())
                    Text("Only the ticked folders are checked against the backups. Everything else on the card is listed as “not checked” on the receipt.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Group {
                if let tree {
                    if tree.isEmpty {
                        Text("No folders on this card.").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List {
                            OutlineGroup(tree, children: \.childrenOrNil) { f in row(f) }
                        }
                        .listStyle(.bordered(alternatesRowBackgrounds: true))
                    }
                } else {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Reading the card's folders…").font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minHeight: 260)

            Text(summary).font(.caption).foregroundStyle(isWhole ? Color.secondary : Color.orange)
            HStack {
                Button("Whole Card") { selected = Set(topIDs) }.disabled(tree == nil || isWhole)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(); dismiss() }.disabled(selected.isEmpty)
                Button("Save & Check Now") {
                    save(); dismiss()
                    runner.start(only: [card.name])
                }
                .keyboardShortcut(.defaultAction).disabled(selected.isEmpty || runner.busy)
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
        .task {
            let root = URL(fileURLWithPath: "/Volumes").appendingPathComponent(card.name)
            let t = await Task.detached(priority: .userInitiated) { CardScan.scan(root) }.value
            tree = t
            let current = cardsW.folders(for: card.name)
            selected = current.isEmpty ? Set(t.map { $0.id }) : Set(current)
        }
    }

    private var topIDs: [String] { (tree ?? []).map { $0.id } }
    private var isWhole: Bool { tree != nil && Set(topIDs).isSubset(of: selected) }
    private var summary: String {
        if selected.isEmpty { return "Tick at least one folder." }
        if isWhole { return "The whole card will be checked." }
        return "Only " + selected.sorted().joined(separator: ", ") + " will be checked."
    }

    private func row(_ f: CardFolder) -> some View {
        let state = check(f)
        return HStack(spacing: 8) {
            Button { toggle(f) } label: {
                Image(systemName: state == 2 ? "checkmark.square.fill" : state == 1 ? "minus.square.fill" : "square")
                    .font(.title3).foregroundStyle(state == 0 ? Color.secondary : passGreen)
            }
            .buttonStyle(.plain)
            Image(systemName: f.isFile ? "doc" : "folder.fill").foregroundStyle(f.isFile ? Color.secondary : Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(f.name).font(.system(.body, design: .monospaced).bold())
                Text(([f.isFile ? nil : "\(f.files) files", Fmt.bytes(f.bytes),
                       f.newest.map { "newest " + Self.day.string(from: $0) }].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture { toggle(f) }
    }

    // 0 = off, 1 = some of it, 2 = on
    private func check(_ f: CardFolder) -> Int {
        if selected.contains(where: { f.id == $0 || f.id.hasPrefix($0 + "/") }) { return 2 }
        if selected.contains(where: { $0.hasPrefix(f.id + "/") }) { return 1 }
        return 0
    }

    private func node(_ id: String) -> CardFolder? {
        func find(_ list: [CardFolder]) -> CardFolder? {
            for n in list {
                if n.id == id { return n }
                if id.hasPrefix(n.id + "/"), let m = find(n.children) { return m }
            }
            return nil
        }
        return find(tree ?? [])
    }

    private func parentID(_ id: String) -> String? {
        guard let i = id.lastIndex(of: "/") else { return nil }
        return String(id[..<i])
    }

    private func toggle(_ f: CardFolder) {
        var s = selected
        if check(f) == 2 {
            if s.contains(f.id) {
                s.remove(f.id)
            } else if let anc = s.first(where: { f.id.hasPrefix($0 + "/") }) {
                // A parent is ticked: untick it and tick its other contents instead.
                s.remove(anc)
                var cur = anc
                while cur != f.id, let n = node(cur) {
                    guard let next = n.children.first(where: { f.id == $0.id || f.id.hasPrefix($0.id + "/") }) else { break }
                    for c in n.children where c.id != next.id { s.insert(c.id) }
                    cur = next.id
                }
            }
        } else {
            s = s.filter { !$0.hasPrefix(f.id + "/") }
            s.insert(f.id)
            // Every subfolder ticked → tick the parent instead.
            var cur = f.id
            while let p = parentID(cur), let pn = node(p), pn.children.allSatisfy({ s.contains($0.id) }) {
                for c in pn.children { s.remove(c.id) }
                s.insert(p)
                cur = p
            }
        }
        selected = s
    }

    private func save() {
        cardsW.setFolders(isWhole ? nil : selected.sorted(), for: card.name)
    }
}

// MARK: - Sidebar list of inserted cards

struct InsertedCardsView: View {
    @EnvironmentObject var cardsW: CardWatcher

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if cardsW.cards.isEmpty {
                Label("No cards inserted", systemImage: "sdcard")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 2)
            }
            ForEach(cardsW.cards) { c in CardButton(card: c) }
        }
    }
}

/// A framed sidebar section with a heading (optionally folds shut like a dropdown).
struct SidebarPanel<Content: View, Trailing: View>: View {
    let title: String
    let icon: String
    var collapsed: Binding<Bool>? = nil
    var summary: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let collapsed {
                    Button { withAnimation(.easeInOut(duration: 0.15)) { collapsed.wrappedValue.toggle() } } label: {
                        heading(chevron: collapsed.wrappedValue)
                    }
                    .buttonStyle(.plain)
                    .help(collapsed.wrappedValue ? "Show \(title.lowercased())" : "Hide \(title.lowercased())")
                } else {
                    heading(chevron: nil)
                }
                trailing()
            }
            if collapsed?.wrappedValue != true {
                content()
            } else if let summary {
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func heading(chevron: Bool?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 12, weight: .bold)).tracking(0.6)
            Spacer()
            if let chevron {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(chevron ? -90 : 0))
            }
        }
        .contentShape(Rectangle())
    }
}

struct CardButton: View {
    @EnvironmentObject var cardsW: CardWatcher
    @EnvironmentObject var runner: CheckRunner
    let card: CardInfo

    var body: some View {
        let chosen = cardsW.folders(for: card.name)
        HStack(spacing: 0) {
            Button { runner.start(only: [card.name]) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sdcard.fill").foregroundStyle(passGreen)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(card.name).font(.system(.body, design: .monospaced).bold()).lineLimit(1)
                        if chosen.isEmpty {
                            Text("\(card.format) · \(Fmt.bytes(card.size)) · whole card")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        } else {
                            Text("Only " + chosen.joined(separator: ", "))
                                .font(.caption.bold()).foregroundStyle(.orange).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6).padding(.leading, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Check \(card.name) now")

            Button { cardsW.chooserFor = card } label: {
                Image(systemName: chosen.isEmpty ? "folder" : "folder.fill.badge.gearshape")
                    .foregroundStyle(chosen.isEmpty ? Color.secondary : Color.orange)
                    .frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Choose which folders on \(card.name) to check")
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chosen.isEmpty ? .clear : Color.orange.opacity(0.5)))
        .disabled(runner.busy)
        .contextMenu {
            Button("Check \(card.name)") { runner.start(only: [card.name]) }
            Button("Choose Folders…") { cardsW.chooserFor = card }
            if !chosen.isEmpty {
                Button("Check Whole Card Again") { cardsW.setFolders(nil, for: card.name) }
            }
            Divider()
            Button("Show in Finder") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/Volumes").appendingPathComponent(card.name))
            }
        }
    }
}

struct Volumes: Codable {
    var cards: [CardInfo]
    var drives: [CardInfo]
}

// MARK: - Sidebar list of backup drives

struct BackupDrivesView: View {
    @EnvironmentObject var cardsW: CardWatcher

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(cardsW.requiredDrives.isEmpty
                 ? "Tick the drives and folders you offload to. A card only passes if it's on all of them."
                 : "Every ticked drive and folder must have the card.")
                .font(.caption).foregroundStyle(cardsW.requiredDrives.isEmpty ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !cardsW.drives.isEmpty || !cardsW.missingDrives.isEmpty {
                HStack {
                    Spacer()
                    Text("CATALOGUE\nDRIVE")
                        .font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).lineSpacing(-1).fixedSize().frame(width: 52)
                        .help("Click a drive's icon below to save a list of every folder and file on it")
                }
                .padding(.bottom, -4)
            }
            ForEach(cardsW.drives) { d in
                row(d.name, detail: "\(Fmt.bytes(d.size)) · \(Fmt.bytes(d.free ?? 0)) free", mounted: true)
            }
            ForEach(cardsW.missingDrives.filter { !CardWatcher.isFolder($0) }, id: \.self) { name in
                row(name, detail: "Not plugged in: checks will fail", mounted: false)
            }
            ForEach(cardsW.allBackupFolders, id: \.self) { f in folderRow(f) }
            Button { cardsW.addBackupFolder() } label: {
                Label("Add Backup Folder…", systemImage: "folder.badge.plus").font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Add a folder you offload to, e.g. on this Mac, as a backup destination")
            CatalogSidebarControls()
        }
    }

    private func folderRow(_ dest: String) -> some View {
        let on = cardsW.isRequired(dest)
        let there = CardWatcher.folderExists(dest)
        return HStack(spacing: 6) {
            Button { cardsW.toggleDrive(dest) } label: {
                HStack(spacing: 8) {
                    Image(systemName: on ? "checkmark.square.fill" : "square").font(.title3)
                        .foregroundStyle(on ? (there ? passGreen : failRed) : Color.secondary)
                    Image(systemName: "folder.fill").foregroundStyle(there ? Color.accentColor : failRed)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(CardWatcher.displayName(dest)).font(.callout.weight(.semibold)).lineLimit(1)
                            .truncationMode(.middle).foregroundStyle(on || !there ? Color.primary : Color.secondary)
                        Text(there ? dest : "Folder not found: checks will fail").font(.caption)
                            .foregroundStyle(there ? Color.secondary : failRed).lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(on ? "Stop requiring \(dest)" : "Require every card to be in \(dest)")
            Button { cardsW.removeBackupFolder(dest) } label: {
                Image(systemName: "minus.circle").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).frame(width: 52)
            .help("Remove this folder from the list (nothing is deleted)")
        }
        .contextMenu {
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: NSString(string: dest).expandingTildeInPath)])
            }.disabled(!there)
            Button("Remove from List") { cardsW.removeBackupFolder(dest) }
        }
    }

    private func row(_ name: String, detail: String, mounted: Bool) -> some View {
        let on = cardsW.isRequired(name)
        return HStack(spacing: 6) {
        Button { cardsW.toggleDrive(name) } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square").font(.title3)
                    .foregroundStyle(on ? (mounted ? passGreen : failRed) : Color.secondary)
                Image(systemName: "externaldrive.fill").foregroundStyle(mounted ? Color.secondary : failRed)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(on || !mounted ? Color.primary : Color.secondary)
                    Text(detail).font(.caption).foregroundStyle(mounted ? Color.secondary : failRed).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(on ? "Stop requiring \(name)" : "Require every card to be on \(name)")
        DriveCatalogButton(drive: name, mounted: mounted).frame(width: 52)
        }
    }
}
