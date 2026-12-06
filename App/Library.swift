import Foundation
import AppKit

/// The receipts "database": plain folders + JSON files in a folder of the user's choosing.
/// Nothing here is part of the app: updates replace only Card Receipt.app, so each Mac keeps its own
/// receipts folder (and the choice of it, in its preferences).
///   <root>/<Project>/project.json
///   <root>/<Project>/<yyyy-MM-dd>/<receipt>.txt / .json / .png
///   <root>/<yyyy-MM-dd>/...            (receipts made before projects existed)
@MainActor
final class Library: ObservableObject {
    /// Where a brand-new install keeps receipts (private to this Mac; change it in Settings).
    static let defaultRoot = NSString(string: "~/Documents/Card Receipts").expandingTildeInPath
    /// Where builds before 20 kept them when no folder had been chosen.
    static let legacyRoot = NSString(string:
        "~/Library/CloudStorage/Dropbox/Screenshots/CARD ERASE RECEIPTS").expandingTildeInPath

    @Published var rootPath: String {
        didSet {
            UserDefaults.standard.set(rootPath, forKey: "rootPath"); Library.claim(rootPath); reload()
            Task { @MainActor in AppState.shared.catalogs.reload() }
        }
    }

    // MARK: Moving the receipts folder

    /// Projects and dated folders at the top of the receipts folder (what "Move Them" moves).
    func movableItems() -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey],
                                                                   options: [.skipsHiddenFiles])) ?? []
        return items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    /// Switches this Mac to `newPath`, moving the projects and dated folders there if asked.
    /// Anything whose name is already taken in the new folder is left where it was.
    func relocate(to newPath: String, moving: Bool) {
        let fm = FileManager.default
        let oldRoot = rootURL.standardizedFileURL.path
        let newURL = URL(fileURLWithPath: newPath, isDirectory: true)
        try? fm.createDirectory(at: newURL, withIntermediateDirectories: true)
        var left: [String] = [], failed: [String] = []
        if moving {
            for item in movableItems() {
                let dst = newURL.appendingPathComponent(item.lastPathComponent, isDirectory: true)
                if fm.fileExists(atPath: dst.path) { left.append(item.lastPathComponent); continue }
                do { try fm.moveItem(at: item, to: dst) } catch { failed.append(item.lastPathComponent) }
            }
            appLog("Moved receipts from \(oldRoot) to \(newPath); left \(left), failed \(failed)")
        }
        let active = activeProjectID
        rootPath = newURL.standardizedFileURL.path
        if moving, let a = active, a.hasPrefix(oldRoot + "/") {
            activeProjectID = rootPath + a.dropFirst(oldRoot.count)
        } else if !moving {
            activeProjectID = nil
        }
        reload()
        selectedProjectID = activeProject?.id ?? projects.first(where: { !$0.isUnfiled })?.id ?? projects.first?.id
        selectedReceiptID = nil
        if !left.isEmpty || !failed.isEmpty {
            errorMessage = (left.isEmpty ? "" : "Not moved, already in the new folder: \(left.joined(separator: ", ")). ")
                + (failed.isEmpty ? "" : "Couldn't move: \(failed.joined(separator: ", ")).")
        }
    }

    // MARK: Which Mac a receipts folder belongs to

    struct Owner: Codable { var id: String; var name: String; var claimed: String }
    static let ownerFileName = ".card-receipt-owner.json"
    /// Shown once after launch when this Mac was moved to its own folder.
    static var switchedNotice: String?

    /// A stable ID for this Mac (its hardware UUID).
    static let machineID: String = {
        var uuid: uuid_t = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        if gethostuuid(&uuid, &wait) == 0 { return UUID(uuid: uuid).uuidString }
        return Host.current().localizedName ?? "this-mac"
    }()
    static var machineName: String { Host.current().localizedName ?? "this Mac" }

    static func owner(of root: String) -> Owner? {
        let url = URL(fileURLWithPath: root).appendingPathComponent(ownerFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Owner.self, from: data)
    }

    /// Marks the folder as this Mac's, unless another Mac already has it.
    static func claim(_ root: String) {
        if owner(of: root) != nil { return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        let o = Owner(id: machineID, name: machineName, claimed: ISO8601DateFormatter().string(from: Date()))
        if let data = try? JSONEncoder().encode(o) {
            try? data.write(to: URL(fileURLWithPath: root).appendingPathComponent(ownerFileName))
        }
    }

    /// "<folder> - <Mac name>" beside a folder another Mac owns (so it's still backed up if that's Dropbox).
    static func ownFolder(besides root: String) -> String {
        let url = URL(fileURLWithPath: root)
        let safe = machineName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let mine = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent) - \(safe)").path
        if let o = owner(of: mine), o.id != machineID { return defaultRoot }
        return mine
    }
    @Published var activeProjectID: String? {
        didSet { UserDefaults.standard.set(activeProjectID, forKey: "activeProjectID") }
    }
    @Published var rehash: Bool {
        didSet { UserDefaults.standard.set(rehash, forKey: "rehash") }
    }
    @Published var projects: [Project] = []
    @Published var selectedProjectID: String?
    @Published var selectedReceiptID: String?
    // UI requests shown by the main window (confirmations / sheets)
    @Published var askDeleteReceipt: Receipt?
    @Published var askDeleteFolder: Project?
    @Published var newSubfolderParent: Project?
    @Published var moveDayFor: Receipt?
    @Published var errorMessage: String?

    var rootURL: URL { URL(fileURLWithPath: rootPath, isDirectory: true) }

    init() {
        let d = UserDefaults.standard
        var root = d.string(forKey: "rootPath")
        if root == nil {
            // First launch of this build: a Mac that was already using the old default keeps it.
            root = FileManager.default.fileExists(atPath: Library.legacyRoot) ? Library.legacyRoot : Library.defaultRoot
            d.set(root, forKey: "rootPath")
        }
        // Each Mac keeps its own receipts: a folder another Mac has claimed (seen through a shared
        // Dropbox) is never used here. This Mac gets its own folder beside it instead.
        if let owner = Library.owner(of: root!), owner.id != Library.machineID {
            let mine = Library.ownFolder(besides: root!)
            Library.switchedNotice = "Receipts on this Mac are now kept in “\(URL(fileURLWithPath: mine).lastPathComponent)”. "
                + "“\(URL(fileURLWithPath: root!).lastPathComponent)” belongs to \(owner.name), so this Mac no longer shows or changes it."
            appLog("Receipts folder \(root!) belongs to \(owner.name); using \(mine)")
            root = mine
            d.set(root, forKey: "rootPath")
            d.removeObject(forKey: "activeProjectID")
        }
        Library.claim(root!)
        rootPath = root!
        activeProjectID = d.string(forKey: "activeProjectID")
        rehash = d.bool(forKey: "rehash")
        reload()
        selectedProjectID = activeProject?.id ?? projects.first?.id
    }

    /// Every project and subfolder, flattened.
    var allFolders: [Project] { projects.flatMap { $0.isUnfiled ? [$0] : $0.allFolders } }

    /// The folder new receipts are saved into (a project or one of its subfolders).
    var activeProject: Project? {
        allFolders.first { $0.id == activeProjectID && !$0.isUnfiled }
    }
    var selectedProject: Project? { allFolders.first { $0.id == selectedProjectID } }

    /// "Project › Subfolder" style label for a folder.
    func label(for folder: Project?) -> String {
        guard let f = folder, !f.isUnfiled else { return "Unfiled" }
        let root = rootURL.standardizedFileURL.pathComponents
        let parts = f.url.standardizedFileURL.pathComponents
        return parts.count > root.count ? parts[root.count...].joined(separator: " › ") : f.name
    }
    var selectedReceipt: Receipt? {
        guard let id = selectedReceiptID else { return nil }
        for p in projects { if let r = p.receipts.first(where: { $0.id == id }) { return r } }
        return nil
    }

    func select(_ r: Receipt) {
        // Select the deepest folder that holds this receipt.
        if let p = allFolders.last(where: { f in f.days.contains(where: { $0.receipts.contains(where: { $0.id == r.id }) }) })
            ?? projects.first(where: { $0.receipts.contains(where: { $0.id == r.id }) }) {
            selectedProjectID = p.id
        }
        selectedReceiptID = r.id
    }

    /// Where the next receipt goes: <active project>/<today>.
    func todayFolder() -> URL {
        let base = activeProject?.url ?? rootURL
        let url = base.appendingPathComponent(Fmt.dayFolder.string(from: Date()), isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func createProject(name: String, notes: String, makeActive: Bool) throws -> Project? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty else { return nil }
        let url = rootURL.appendingPathComponent(clean, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let meta = ProjectMeta(name: clean, notes: notes, created: Fmt.iso.string(from: Date()))
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        try enc.encode(meta).write(to: url.appendingPathComponent("project.json"))
        reload()
        if makeActive { activeProjectID = url.path }
        selectedProjectID = url.path
        return projects.first { $0.id == url.path }
    }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        var result: [Project] = []
        var unfiledDays: [Day] = []
        let items = (try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        for url in items where url.hasDirectoryPath {
            let name = url.lastPathComponent
            if CatalogFile.isCatalogFolder(name) { continue }
            if Fmt.dayFolder.date(from: name) != nil {
                unfiledDays.append(Library.loadDay(url))
                continue
            }
            result.append(Library.loadFolder(url, isSubfolder: false, depth: 0))
        }
        result.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !unfiledDays.isEmpty {
            result.append(Project(name: "Unfiled", url: rootURL, notes: "Receipts made before projects, or with no active project.",
                                  isUnfiled: true, days: unfiledDays.sorted { $0.name > $1.name }))
        }
        projects = result
    }

    /// A project or subfolder: date-named subfolders are days, anything else is a subfolder.
    static func loadFolder(_ url: URL, isSubfolder: Bool, depth: Int) -> Project {
        let fm = FileManager.default
        var notes = ""
        if let data = try? Data(contentsOf: url.appendingPathComponent("project.json")),
           let meta = try? JSONDecoder().decode(ProjectMeta.self, from: data) {
            notes = meta.notes
        }
        var days: [Day] = [], children: [Project] = []
        let subs = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                 options: [.skipsHiddenFiles])) ?? []).filter { $0.hasDirectoryPath }
        for sub in subs where !CatalogFile.isCatalogFolder(sub.lastPathComponent) {
            if Fmt.dayFolder.date(from: sub.lastPathComponent) != nil {
                days.append(loadDay(sub))
            } else if depth < 6 {
                children.append(loadFolder(sub, isSubfolder: true, depth: depth + 1))
            }
        }
        children.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return Project(name: url.lastPathComponent, url: url, notes: notes, isUnfiled: false,
                       isSubfolder: isSubfolder, days: days.sorted { $0.name > $1.name }, children: children)
    }

    func createSubfolder(in parent: Project, name: String, makeActive: Bool) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty else { return }
        if Fmt.dayFolder.date(from: clean) != nil {
            throw NSError(domain: "CardReceipt", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "A subfolder can't be named like a date (yyyy-MM-dd): those are the daily folders."])
        }
        let url = parent.url.appendingPathComponent(clean, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        reload()
        if makeActive { activeProjectID = url.path }
        selectedProjectID = url.path
    }

    // MARK: Move (drag a receipt onto a project/folder or a day)

    /// The folder (project, subfolder or the root for Unfiled) a receipt lives in.
    func folder(of r: Receipt) -> URL { r.dayURL.deletingLastPathComponent() }

    func receipt(id: String) -> Receipt? {
        for p in projects { if let r = p.receipts.first(where: { $0.id == id }) { return r } }
        return nil
    }

    /// Moves a receipt's files (text, data, screenshots) into <folder>/<day>.
    /// folder nil = keep its folder; day nil = keep its day. The check's own date and time are never changed.
    func move(_ r: Receipt, to folder: Project? = nil, day: String? = nil) throws {
        let fm = FileManager.default
        let targetFolder = folder.map { $0.isUnfiled ? rootURL : $0.url } ?? self.folder(of: r)
        let dayName = day ?? r.dayURL.lastPathComponent
        let dest = targetFolder.appendingPathComponent(dayName, isDirectory: true)
        if dest.standardizedFileURL == r.dayURL.standardizedFileURL { return }
        var files = [r.txtURL] + r.screenshotURLs
        if let j = r.jsonURL { files.append(j) }
        files = files.filter { fm.fileExists(atPath: $0.path) }
        for f in files where fm.fileExists(atPath: dest.appendingPathComponent(f.lastPathComponent).path) {
            throw NSError(domain: "CardReceipt", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "There's already a receipt called \(f.lastPathComponent) there."])
        }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for f in files { try fm.moveItem(at: f, to: dest.appendingPathComponent(f.lastPathComponent)) }

        // Keep the receipt's "project" field in step with where it now lives.
        if let old = r.jsonURL {
            let j = dest.appendingPathComponent(old.lastPathComponent)
            if let data = try? Data(contentsOf: j),
               var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let f = folder ?? allFolders.first { $0.url.standardizedFileURL == targetFolder.standardizedFileURL }
                obj["project"] = (f == nil || f!.isUnfiled) ? "" : label(for: f)
                if let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                    try? out.write(to: j)
                }
            }
        }
        // Tidy up the old day folder if the move emptied it.
        let left = ((try? fm.contentsOfDirectory(atPath: r.dayURL.path)) ?? []).filter { !$0.hasPrefix(".") }
        if left.isEmpty { try? fm.removeItem(at: r.dayURL) }

        let newID = (r.jsonURL.map { dest.appendingPathComponent($0.lastPathComponent) }
                     ?? dest.appendingPathComponent(r.txtURL.lastPathComponent)).path
        reload()
        if selectedReceiptID == r.id { selectedReceiptID = newID }
    }

    /// Drop handler: receipt ids dragged from the list.
    @discardableResult
    func moveDropped(_ ids: [String], to folder: Project? = nil, day: String? = nil) -> Bool {
        var moved = false
        for id in ids {
            guard let r = receipt(id: id) else { continue }
            do { try move(r, to: folder, day: day); moved = true }
            catch { errorMessage = error.localizedDescription; break }
        }
        return moved
    }

    // MARK: Delete (always to the Trash, so it can be put back)

    func trash(_ r: Receipt) throws {
        let fm = FileManager.default
        var files = [r.txtURL] + r.screenshotURLs
        if let j = r.jsonURL { files.append(j) }
        for f in files where fm.fileExists(atPath: f.path) {
            try Trash.move(f)
        }
        // Remove the day folder too if nothing is left in it.
        let left = ((try? fm.contentsOfDirectory(atPath: r.dayURL.path)) ?? []).filter { !$0.hasPrefix(".") }
        if left.isEmpty { try? Trash.move(r.dayURL) }
        if selectedReceiptID == r.id { selectedReceiptID = nil }
        reload()
    }

    func trash(folder: Project) throws {
        if folder.isUnfiled {
            // "Unfiled" is the dated folders at the top of the receipts folder: bin just those.
            for d in folder.days { try Trash.move(d.url) }
            selectedReceiptID = nil
            reload()
            if selectedProject == nil { selectedProjectID = projects.first?.id }
            return
        }
        guard folder.url.standardizedFileURL != rootURL.standardizedFileURL else { return }
        try Trash.move(folder.url)
        if activeProjectID.map({ $0.hasPrefix(folder.url.path) }) == true { activeProjectID = nil }
        if selectedProjectID.map({ $0.hasPrefix(folder.url.path) }) == true { selectedProjectID = projects.first?.id }
        selectedReceiptID = nil
        reload()
        if selectedProject == nil { selectedProjectID = projects.first?.id }
    }

    static func loadDay(_ url: URL) -> Day {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                 options: [.skipsHiddenFiles])) ?? []
        var receipts: [Receipt] = []
        var covered = Set<String>()
        for f in files where f.pathExtension == "json" {
            if let r = loadReceipt(json: f) {
                receipts.append(r)
                covered.insert(f.deletingPathExtension().lastPathComponent)
            }
        }
        for f in files where f.pathExtension == "txt" {
            let base = f.deletingPathExtension().lastPathComponent
            if !covered.contains(base), let r = legacyReceipt(txt: f) { receipts.append(r) }
        }
        return Day(name: url.lastPathComponent, url: url, receipts: receipts.sorted { $0.date > $1.date })
    }

    static func loadReceipt(json url: URL) -> Receipt? {
        guard let data = try? Data(contentsOf: url),
              let rec = try? JSONDecoder().decode(ReceiptRecord.self, from: data) else { return nil }
        let day = url.deletingLastPathComponent()
        return Receipt(record: rec, dayURL: day, jsonURL: url,
                       txtURL: day.appendingPathComponent(rec.receipt),
                       date: Fmt.iso.date(from: rec.date) ?? Date.distantPast)
    }

    /// Receipts saved by the first version of the script (text only).
    static func legacyReceipt(txt url: URL) -> Receipt? {
        let base = url.deletingPathExtension().lastPathComponent
        let parts = base.split(separator: "_").map(String.init)
        guard parts.count >= 4, let verdict = parts.last, verdict == "PASS" || verdict == "FAIL" else { return nil }
        let date = Fmt.legacy.date(from: parts[0] + "_" + parts[1]) ?? Date.distantPast
        let card = parts[2..<(parts.count - 1)].joined(separator: "_")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var files = 0, bytes: Int64 = 0, found: [String] = [], problems: [String] = [], device = "", format = ""
        var inProblems = false
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("Files:"), files == 0 {
                files = Int(t.dropFirst(6).trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "") ?? 0
            } else if t.hasPrefix("Total:"), bytes == 0 {
                let n = t.dropFirst(6).trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? ""
                bytes = Int64(n.replacingOccurrences(of: ",", with: "")) ?? 0
            } else if t.hasPrefix("✅ ") {
                found.append(String(t.dropFirst(2)))
            } else if t.hasPrefix("Device:") {
                let bits = t.components(separatedBy: "Format:")
                device = bits[0].replacingOccurrences(of: "Device:", with: "").trimmingCharacters(in: .whitespaces)
                if bits.count > 1 { format = bits[1].trimmingCharacters(in: .whitespaces) }
            }
            if t == "PROBLEMS:" { inProblems = true; continue }
            if inProblems { if t.hasPrefix("- ") { problems.append(String(t.dropFirst(2))) } else if t.isEmpty { inProblems = false } }
        }
        let png = url.deletingPathExtension().appendingPathExtension("png")
        let rec = ReceiptRecord(card: card, verdict: verdict, ok: verdict == "PASS", date: Fmt.iso.string(from: date),
                                project: "", host: "", files: files, bytes: bytes, device: device, format: format,
                                card_uuid: "", drives_checked: found, found_on: found, problems: problems, rehash: false,
                                screenshots: FileManager.default.fileExists(atPath: png.path) ? [png.lastPathComponent] : [],
                                receipt: url.lastPathComponent, detail: nil)
        return Receipt(record: rec, dayURL: url.deletingLastPathComponent(), jsonURL: nil, txtURL: url, date: date)
    }
}
