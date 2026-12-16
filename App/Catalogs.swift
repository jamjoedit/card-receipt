import SwiftUI
import AppKit

// MARK: - Drive catalogs
//
// A catalog is a snapshot of every folder and file on a drive (path, size, modified date), so a
// drive can be browsed and searched after it's unplugged. Catalogs are saved in the project that
// receipts are saving to, in a "Drive Catalogues" folder: <project>/Drive Catalogues/<DRIVE>.drivecatalog
//
// Drives are only ever read: the scan lists folders and reads file sizes and dates, nothing more.
// Catalogues are written to the receipts folder, never to the drive being catalogued.
//
// File format (version 1):
//   line 1: "CARD-RECEIPT-CATALOG 1"
//   line 2: header JSON (CatalogHeader)
//   rest:   LZFSE-compressed UTF-8 lines "F|D <tab> size <tab> modified (unix secs) <tab> path"

struct CatalogHeader: Codable, Hashable, Sendable {
    /// 1 = build 27–28, which could leave out folders next to a .DS_Store. 2 = complete.
    static let current = 2
    var version = CatalogHeader.current
    var incomplete: Bool { version < 2 }
    var drive: String
    var volumeUUID: String?
    var capacity: Int64
    var free: Int64
    var scanned: String          // ISO date
    var files: Int
    var folders: Int
    var bytes: Int64
    var seconds: Double
    var mac: String?
    var scannedDate: Date { Fmt.iso.date(from: scanned) ?? .distantPast }
}

struct CatalogInfo: Identifiable, Hashable, Sendable {
    var url: URL
    var header: CatalogHeader
    var project: String          // "Project › Subfolder", or "No project"
    var id: String { url.path }
}

struct CatalogHit: Identifiable, Hashable, Sendable {
    var id: String { catalog.path + "\u{0}" + path }
    var catalog: URL
    var drive: String
    var path: String
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
    var size: Int64
    var modified: Date
    var isDir: Bool
}

enum CatalogFile {
    static let magic = "CARD-RECEIPT-CATALOG 1"
    static let ext = "drivecatalog"
    static let folderName = "Drive Catalogues"
    /// What the folder was called in build 27; renamed when found.
    static let legacyFolderName = "Drive Catalogs"
    static func isCatalogFolder(_ name: String) -> Bool { name == folderName || name == legacyFolderName }

    /// Things on a drive that aren't the user's files.
    static let skip: Set<String> = [".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems",
        ".DocumentRevisions-V100", ".DS_Store", ".com.apple.timemachine.donotpresent", ".apdisk",
        "$RECYCLE.BIN", "System Volume Information", ".PKInstallSandboxManager-SystemSoftware"]

    static func readHeader(_ url: URL) -> CatalogHeader? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 64 * 1024) else { return nil }
        let lines = data.split(separator: UInt8(ascii: "\n"), maxSplits: 2, omittingEmptySubsequences: false)
        guard lines.count >= 2, String(decoding: lines[0], as: UTF8.self) == magic else { return nil }
        return try? JSONDecoder().decode(CatalogHeader.self, from: Data(lines[1]))
    }

    /// Walks the whole drive. Calls `progress` every few thousand items; stops if `cancelled()`.
    static func scan(root: URL, drive: String, progress: @escaping @Sendable (Int) -> Void,
                     cancelled: () -> Bool) throws -> (CatalogHeader, Data) {
        let start = Date()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .totalFileAllocatedSizeKey,
                                      .contentModificationDateKey]
        let rootPath = root.standardizedFileURL.path
        var body = Data()
        body.reserveCapacity(4 << 20)
        var files = 0, folders = 0, bytes: Int64 = 0, seen = 0
        let fm = FileManager.default
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                     errorHandler: { _, _ in true }) else {
            throw NSError(domain: "CardReceipt", code: 3, userInfo: [NSLocalizedDescriptionKey: "Couldn't read \(drive)."])
        }
        for case let url as URL in en {
            let name = url.lastPathComponent
            let v = try? url.resourceValues(forKeys: Set(keys))
            let isDir = v?.isDirectory == true && v?.isSymbolicLink != true
            if skip.contains(name) || name.hasPrefix("._") {
                // Only skip *into* a skipped folder. Calling skipDescendants() on a file skips the
                // last folder listed instead, which dropped whole folders next to a .DS_Store.
                if isDir { en.skipDescendants() }
                continue
            }
            var path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            path.removeFirst(rootPath.count + 1)
            // Tabs and line breaks would break the line format (Finder's hidden "Icon\r" files end in one).
            path = path.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: "")
            let mtime = Int64(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)
            let size = isDir ? 0 : Int64(v?.fileSize ?? 0)
            if isDir { folders += 1 } else { files += 1; bytes += size }
            body.append(contentsOf: Array("\(isDir ? "D" : "F")\t\(size)\t\(mtime)\t\(path)\n".utf8))
            seen += 1
            if seen % 3000 == 0 {
                progress(seen)
                if cancelled() { throw CancellationError() }
            }
        }
        progress(seen)
        let vals = try? root.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeTotalCapacityKey,
                                                       .volumeAvailableCapacityKey])
        let header = CatalogHeader(drive: drive, volumeUUID: vals?.volumeUUIDString,
                                   capacity: Int64(vals?.volumeTotalCapacity ?? 0),
                                   free: Int64(vals?.volumeAvailableCapacity ?? 0),
                                   scanned: Fmt.iso.string(from: Date()), files: files, folders: folders,
                                   bytes: bytes, seconds: Date().timeIntervalSince(start),
                                   mac: nil)   // no Mac name: catalogues may be seen from other Macs
        return (header, body)
    }

    static func write(header: CatalogHeader, body: Data, to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        var out = Data((magic + "\n").utf8)
        out.append(try enc.encode(header))
        out.append(UInt8(ascii: "\n"))
        out.append(try (body as NSData).compressed(using: .lzfse) as Data)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp")
        try out.write(to: tmp)
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: url)
        }
    }
}

/// A catalog read into memory for browsing and searching.
final class LoadedCatalog: @unchecked Sendable {
    let url: URL
    let header: CatalogHeader
    var paths: [String] = []
    var sizes: [Int64] = []
    var mtimes: [Int64] = []
    var isDir: [Bool] = []
    /// Parent folder ("" = top of the drive) → indexes of what's inside it.
    var children: [String: [Int]] = [:]
    /// Folder → total bytes / file count of everything below it.
    var folderBytes: [String: Int64] = [:]
    var folderFiles: [String: Int] = [:]

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let parts = data.split(separator: UInt8(ascii: "\n"), maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, String(decoding: parts[0], as: UTF8.self) == CatalogFile.magic,
              let h = try? JSONDecoder().decode(CatalogHeader.self, from: Data(parts[1])),
              let body = try? (Data(parts[2]) as NSData).decompressed(using: .lzfse) as Data else { return nil }
        self.url = url
        header = h
        let text = String(decoding: body, as: UTF8.self)
        paths.reserveCapacity(h.files + h.folders)
        for line in text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: true).map({ Substring($0) }) {
            let f = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard f.count == 4 else { continue }
            let path = String(f[3])
            let dir = f[0] == "D"
            let size = Int64(f[1]) ?? 0
            let i = paths.count
            paths.append(path); sizes.append(size); mtimes.append(Int64(f[2]) ?? 0); isDir.append(dir)
            children[Self.parent(path), default: []].append(i)
            if !dir {
                var p = Self.parent(path)
                while true {
                    folderBytes[p, default: 0] += size
                    folderFiles[p, default: 0] += 1
                    if p.isEmpty { break }
                    p = Self.parent(p)
                }
            }
        }
    }

    static func parent(_ path: String) -> String {
        guard let i = path.lastIndex(of: "/") else { return "" }
        return String(path[..<i])
    }

    func name(_ i: Int) -> String { (paths[i] as NSString).lastPathComponent }
    func date(_ i: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(mtimes[i])) }

    func hits(matching q: String, limit: Int) -> (hits: [CatalogHit], total: Int) {
        var out: [CatalogHit] = [], total = 0
        for i in paths.indices {
            let p = paths[i]
            let n = p.lastIndex(of: "/").map { p[p.index(after: $0)...] } ?? Substring(p)
            if n.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                total += 1
                if out.count < limit {
                    out.append(CatalogHit(catalog: url, drive: header.drive, path: p,
                                          size: isDir[i] ? (folderBytes[p] ?? 0) : sizes[i],
                                          modified: date(i), isDir: isDir[i]))
                }
            }
        }
        return (out, total)
    }
}

/// Keeps catalogs read from disk, reloading one when its file changes.
actor CatalogCache {
    static let shared = CatalogCache()
    private var loaded: [URL: (Date, LoadedCatalog)] = [:]

    func get(_ url: URL) -> LoadedCatalog? {
        let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if let (d, c) = loaded[url], d == m { return c }
        guard let c = LoadedCatalog(url: url) else { return nil }
        loaded[url] = (m, c)
        return c
    }
    func forget(_ url: URL) { loaded[url] = nil }
}

// MARK: - Store

@MainActor
final class CatalogStore: ObservableObject {
    @Published var catalogs: [CatalogInfo] = []
    /// Drive → items found so far, while it's being catalogued.
    @Published var scanning: [String: Int] = [:]
    @Published var queued: [String] = []
    @Published var message: String?
    /// The catalog shown in the Drive Catalogs window, and the folder open in it ("" = top).
    @Published var selection: URL? { didSet { if oldValue != selection { browsePath = "" } } }
    @Published var browsePath = ""
    @Published var autoCatalog: Bool = UserDefaults.standard.bool(forKey: "autoCatalog") {
        didSet { UserDefaults.standard.set(autoCatalog, forKey: "autoCatalog") }
    }
    let library: Library
    private var current: Task<Void, Never>?
    private var cancelFlag = CancelFlag()

    final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
        func set() { lock.lock(); v = true; lock.unlock() }
    }

    init(library: Library) {
        self.library = library
        reload()
    }

    /// The project (top level, not a subfolder like a roll) that the active folder belongs to.
    /// Drives change from project to project, so catalogues live with the project.
    var destinationProject: Project? {
        guard let a = library.activeProject else { return nil }
        return library.projects.first { !$0.isUnfiled && (a.url.path == $0.url.path || a.url.path.hasPrefix($0.url.path + "/")) }
    }
    /// Where new catalogues go: <project>/Drive Catalogues (or the receipts folder itself with no project).
    var destinationFolder: URL {
        (destinationProject?.url ?? library.rootURL).appendingPathComponent(CatalogFile.folderName, isDirectory: true)
    }
    var destinationLabel: String { destinationProject?.name ?? "No project" }

    /// Catalogues of a top-level project (nil = the ones not in any project).
    func catalogues(of project: Project?) -> [CatalogInfo] {
        let list: [CatalogInfo]
        if let p = project, !p.isUnfiled {
            let base = p.url.standardizedFileURL.path + "/"
            list = catalogs.filter { $0.url.standardizedFileURL.path.hasPrefix(base) }
        } else {
            list = catalogs.filter { $0.project == "No project" }
        }
        return list.sorted { $0.header.drive.localizedStandardCompare($1.header.drive) == .orderedAscending }
    }

    func reload() {
        let root = library.rootURL
        Task.detached(priority: .utility) {
            let found = Self.findCatalogs(root: root)
            await MainActor.run {
                self.catalogs = found
                self.redoIncomplete()
            }
        }
    }

    private var redone = Set<String>()
    /// Catalogues from the older scanner may be missing folders: redo them once the drive is plugged in.
    func redoIncomplete() {
        let fm = FileManager.default
        let drives = Set(catalogs.filter { $0.header.incomplete }.map(\.header.drive))
            .filter { !redone.contains($0) && fm.fileExists(atPath: "/Volumes/\($0)") }
        guard !drives.isEmpty else { return }
        redone.formUnion(drives)
        appLog("Catalog: redoing older catalogues of \(drives.sorted().joined(separator: ", "))")
        // Redo each older catalogue where it is (in its own project), not in the active project.
        for c in catalogs where c.header.incomplete && drives.contains(c.header.drive) {
            pendingDest[c.header.drive] = c.url
        }
        catalog(drives.sorted(), quietly: true)
    }
    /// Drive → where its next catalogue goes, when it isn't the active project.
    private var pendingDest: [String: URL] = [:]

    nonisolated static func findCatalogs(root: URL) -> [CatalogInfo] {
        let fm = FileManager.default
        renameLegacyFolders(root: root)
        liftToProjects(root: root)
        var out: [CatalogInfo] = []
        let rootParts = root.standardizedFileURL.pathComponents
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                     options: [.skipsHiddenFiles]) else { return [] }
        for case let url as URL in en {
            if en.level > 8 { en.skipDescendants(); continue }
            guard url.pathExtension == CatalogFile.ext, let h = CatalogFile.readHeader(url) else { continue }
            let owner = url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.pathComponents
            let label = owner.count > rootParts.count ? owner[rootParts.count...].joined(separator: " › ") : "No project"
            out.append(CatalogInfo(url: url, header: h, project: label))
        }
        return out.sorted { ($0.project, $0.header.drive) < ($1.project, $1.header.drive) }
    }

    /// Builds 27–29 saved catalogues in the active subfolder (e.g. a roll). They belong to the
    /// project, so move them up to <project>/Drive Catalogues, keeping the newer one of each drive.
    nonisolated static func liftToProjects(root: URL) {
        let fm = FileManager.default
        let rootParts = root.standardizedFileURL.pathComponents
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
        var deep: [URL] = []
        for case let url as URL in en {
            if en.level > 8 { en.skipDescendants(); continue }
            guard url.pathExtension == CatalogFile.ext else { continue }
            // root/<project>/Drive Catalogues/x = project level. Anything deeper is in a subfolder.
            if url.standardizedFileURL.pathComponents.count > rootParts.count + 3 { deep.append(url) }
        }
        for u in deep {
            let project = rootParts.count < u.standardizedFileURL.pathComponents.count
                ? root.appendingPathComponent(u.standardizedFileURL.pathComponents[rootParts.count], isDirectory: true) : root
            let folder = project.appendingPathComponent(CatalogFile.folderName, isDirectory: true)
            let dest = folder.appendingPathComponent(u.lastPathComponent)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: dest.path) {
                try? fm.moveItem(at: u, to: dest)
            } else if let a = CatalogFile.readHeader(u), let b = CatalogFile.readHeader(dest), a.scannedDate > b.scannedDate {
                _ = try? fm.replaceItemAt(dest, withItemAt: u)
            } else {
                try? fm.trashItem(at: u, resultingItemURL: nil)
            }
            // Tidy the now-empty "Drive Catalogues" folder in the subfolder.
            let old = u.deletingLastPathComponent()
            let left = (try? fm.contentsOfDirectory(atPath: old.path)) ?? []
            if left.allSatisfy({ $0 == ".DS_Store" }) {
                for f in left { try? fm.removeItem(at: old.appendingPathComponent(f)) }
                try? fm.removeItem(at: old)   // empty folder: Dropbox can refuse the Trash for these
            }
        }
    }

    /// "Drive Catalogs" (build 27) → "Drive Catalogues".
    nonisolated static func renameLegacyFolders(root: URL) {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                     options: [.skipsHiddenFiles]) else { return }
        var old: [URL] = []
        for case let url as URL in en {
            if en.level > 8 { en.skipDescendants(); continue }
            if url.lastPathComponent == CatalogFile.legacyFolderName && url.hasDirectoryPath { old.append(url); en.skipDescendants() }
        }
        for u in old {
            let new = u.deletingLastPathComponent().appendingPathComponent(CatalogFile.folderName, isDirectory: true)
            if !fm.fileExists(atPath: new.path) {
                try? fm.moveItem(at: u, to: new)
            } else {   // both exist: move the files across, newer names win only if missing
                for f in (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? [] {
                    let d = new.appendingPathComponent(f.lastPathComponent)
                    if !fm.fileExists(atPath: d.path) { try? fm.moveItem(at: f, to: d) }
                }
                if ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty {
                    try? fm.removeItem(at: u)
                }
            }
        }
    }

    /// Newest catalog of this drive, in any project.
    func latest(for drive: String) -> CatalogInfo? {
        catalogs.filter { $0.header.drive == drive }.max { $0.header.scannedDate < $1.header.scannedDate }
    }

    func isBusy(_ drive: String) -> Bool { scanning[drive] != nil || queued.contains(drive) }

    /// Catalogs these drives one after another (whole drive each time).
    /// into: the project to save in (default: the active project).
    func catalog(_ drives: [String], quietly: Bool = false, into project: Project? = nil) {
        if let p = project {
            let folder = (p.isUnfiled ? library.rootURL : p.url).appendingPathComponent(CatalogFile.folderName, isDirectory: true)
            for d in drives where scanning[d] == nil { pendingDest[d] = folder.appendingPathComponent("\(d).\(CatalogFile.ext)") }
        }
        for d in drives where !queued.contains(d) && scanning[d] == nil { queued.append(d) }
        runNext(quietly: quietly)
    }

    func cancelAll() {
        queued.removeAll()
        cancelFlag.set()
    }

    /// After a check: refresh the catalogs of the ticked drives that are plugged in.
    func afterCheck(drives: [String]) {
        guard autoCatalog, !drives.isEmpty else { return }
        catalog(drives, quietly: true)
    }

    private func runNext(quietly: Bool) {
        guard current == nil, !queued.isEmpty else { return }
        let drive = queued.removeFirst()
        let root = URL(fileURLWithPath: "/Volumes").appendingPathComponent(drive, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else {
            message = "\(drive) isn't plugged in, so it wasn't catalogued."
            runNext(quietly: quietly); return
        }
        let dest = pendingDest.removeValue(forKey: drive)
            ?? destinationFolder.appendingPathComponent("\(drive).\(CatalogFile.ext)")
        // Drives are only ever read: never save a catalogue onto the drive it lists.
        if dest.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") {
            message = "\(drive) wasn't catalogued: the receipts folder is on that drive, and drives are only ever read, never written to."
            runNext(quietly: quietly); return
        }
        let flag = CancelFlag()
        cancelFlag = flag
        scanning[drive] = 0
        appLog("Catalog: scanning \(drive) → \(dest.path)")
        current = Task.detached(priority: quietly ? .background : .utility) { [weak self] in
            var failure: String?
            var header: CatalogHeader?
            do {
                let (h, body) = try CatalogFile.scan(root: root, drive: drive, progress: { n in
                    Task { @MainActor in if self?.scanning[drive] != nil { self?.scanning[drive] = n } }
                }, cancelled: { flag.value })
                try CatalogFile.write(header: h, body: body, to: dest)
                await CatalogCache.shared.forget(dest)
                header = h
            } catch is CancellationError {
                failure = "Cataloguing \(drive) was stopped."
            } catch {
                failure = "Couldn't catalogue \(drive): \(error.localizedDescription)"
            }
            await MainActor.run {
                guard let self else { return }
                self.scanning[drive] = nil
                self.current = nil
                if let h = header {
                    appLog("Catalog: \(drive) done, \(h.files) files, \(h.folders) folders in \(Int(h.seconds))s")
                    if !quietly { self.message = "Catalogued \(drive): \(h.files.formatted()) files, \(Fmt.bytes(h.bytes))." }
                } else if let failure {
                    appLog("Catalog: \(failure)")
                    self.message = failure
                }
                self.reload()
                self.runNext(quietly: quietly)
            }
        }
    }

    func search(_ q: String, limit: Int = 2000) async -> (hits: [CatalogHit], total: Int) {
        let urls = catalogs.map(\.url)
        return await Task.detached(priority: .userInitiated) {
            var hits: [CatalogHit] = [], total = 0
            for u in urls {
                guard let c = await CatalogCache.shared.get(u) else { continue }
                let r = c.hits(matching: q, limit: max(0, limit - hits.count))
                hits += r.hits; total += r.total
            }
            return (hits, total)
        }.value
    }

    func trash(_ info: CatalogInfo) {
        do { try Trash.move(info.url) } catch { message = error.localizedDescription }
        Task { await CatalogCache.shared.forget(info.url) }
        reload()
    }

    /// Saves every folder and file of a catalog as a CSV spreadsheet.
    func exportCSV(_ info: CatalogInfo) {
        let p = NSSavePanel()
        p.title = "Export Catalogue"
        p.nameFieldStringValue = "\(info.header.drive) catalogue \(Fmt.dayFolder.string(from: info.header.scannedDate)).csv"
        p.allowedContentTypes = [.commaSeparatedText]
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let dest = p.url else { return }
        Task.detached(priority: .userInitiated) {
            guard let c = await CatalogCache.shared.get(info.url) else { return }
            func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            let df = ISO8601DateFormatter()
            var out = "Drive,Folder,Name,Kind,Size (bytes),Size,Modified\n"
            for i in c.paths.indices {
                let p = c.paths[i]
                let size = c.isDir[i] ? (c.folderBytes[p] ?? 0) : c.sizes[i]
                out += [q(c.header.drive), q(LoadedCatalog.parent(p)), q(c.name(i)), c.isDir[i] ? "Folder" : "File",
                        String(size), q(Fmt.bytes(size)), df.string(from: c.date(i))].joined(separator: ",") + "\n"
            }
            let ok = (try? out.write(to: dest, atomically: true, encoding: .utf8)) != nil
            await MainActor.run {
                if ok { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
                else { self.message = "Couldn't save the CSV." }
            }
        }
    }
}

// MARK: - Window

@MainActor
enum CatalogWindow {
    private static var window: NSWindow?

    static func show(selecting drive: String? = nil, catalog: URL? = nil) {
        let s = AppState.shared
        if let drive, let c = s.catalogs.latest(for: drive) { s.catalogs.selection = c.url }
        if let catalog { s.catalogs.selection = catalog }
        if window == nil {
            let root = CatalogsView().environmentObject(s.catalogs).environmentObject(s.cards)
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            let w = NSWindow(contentViewController: host)
            w.title = "Drive Catalogues"
            w.styleMask.insert([.resizable, .miniaturizable, .closable])
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 820, height: 480)
            w.setContentSize(NSSize(width: 1100, height: 700))
            w.center()
            w.setFrameAutosaveName("CardReceiptCatalogs")
            window = w
        }
        s.catalogs.reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
