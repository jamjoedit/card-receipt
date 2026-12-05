import Foundation

// MARK: - What card_receipt.py writes next to each receipt (<receipt>.json)

struct CardFile: Codable, Hashable {
    var path: String
    var size: Int64
}

struct DriveResult: Codable, Hashable, Identifiable {
    var drive: String
    var ok: Bool
    var folder: String
    var matched: Int
    var bytes: Int64
    var mhl_ok: Int
    var mhl_files: [String]
    var copied_by: String
    var copied_at: String
    var missing: [String]
    var wrong_size: [String]
    var not_in_mhl: [String]
    var mhl_size: [String]
    var folders: [String]?        // every roll folder used on this drive (a card can hold several rolls)
    var card_folders: [String]?   // the card folder each roll is a copy of
    var status: String?           // "Not mounted" / "No backup of this card found"
    var exists_only: [String]?    // folder checks: no usable checksum, but found on the drive by name + size
    var id: String { drive }
    var rollFolders: [String] { folders ?? [folder] }
}

struct SkippedItem: Codable, Hashable {
    var path: String
    var files: Int
    var bytes: Int64
}

struct ReceiptDetail: Codable, Hashable {
    var drives: [DriveResult]
    var card_files: [CardFile]
}

struct ReceiptRecord: Codable, Hashable {
    var card: String
    var verdict: String
    var ok: Bool
    var date: String
    var project: String
    var host: String
    var files: Int
    var bytes: Int64
    var device: String
    var format: String
    var card_uuid: String
    var drives_checked: [String]
    var found_on: [String]
    var problems: [String]
    var rehash: Bool
    var screenshots: [String]
    var receipt: String
    var detail: ReceiptDetail?
    var folders: [String]?        // only these card folders were checked (nil/empty = whole card)
    var skipped: [SkippedItem]?   // what was on the card but not checked
    var drives_required: Bool?    // drives were picked in the app and all had to hold the card
    var kind: String?             // "folder" = a custom location, not a card
    var source: String?           // the custom folder's full path
    var exists_only: Bool?        // folder check: files only had to exist (no checksum list)
    var existsOnly: Bool { exists_only == true }
    /// Files that passed only because they were found by name + size (no Silverstack checksum).
    var looseCount: Int { Set((detail?.drives ?? []).flatMap { $0.exists_only ?? [] }).count }
    /// Passed, but some files have no checksum behind them (shown orange).
    var passedWithWarnings: Bool { ok && looseCount > 0 }

    var isFolder: Bool { kind == "folder" }

    var isPartial: Bool { !(folders ?? []).isEmpty }

    /// Camera/sound media files on the card (not sidecars, thumbnails or XML), by file name.
    var clipNames: [String] {
        let media: Set<String> = ["mov", "mp4", "mxf", "braw", "r3d", "ari", "arx", "mts", "m2ts", "avi",
                                  "crm", "insv", "wav", "bwf", "mkv", "dng"]
        let names = (detail?.card_files ?? []).map { ($0.path as NSString).lastPathComponent }
            .filter { media.contains(($0 as NSString).pathExtension.lowercased()) && !$0.hasPrefix(".") }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    var skippedSummary: String {
        (skipped ?? []).map { "\($0.path) (\($0.files) files, \(Fmt.bytes($0.bytes)))" }.joined(separator: ", ")
    }
}

struct CardInfo: Codable, Hashable, Identifiable {
    var name: String
    var device: String
    var format: String
    var size: Int64
    var free: Int64?
    var id: String { name }
}

// MARK: - App model

struct Receipt: Identifiable, Hashable {
    var id: String { (jsonURL ?? txtURL).path }
    var record: ReceiptRecord
    var dayURL: URL
    var jsonURL: URL?
    var txtURL: URL
    var date: Date

    var screenshotURLs: [URL] {
        record.screenshots.map { dayURL.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

struct Day: Identifiable, Hashable {
    var id: String { url.path }
    var name: String
    var url: URL
    var receipts: [Receipt]
    var date: Date? { Fmt.dayFolder.date(from: name) }
}

struct ProjectMeta: Codable {
    var name: String
    var notes: String
    var created: String
}

/// A project or a subfolder inside one. Holds dated day folders and further subfolders.
struct Project: Identifiable, Hashable {
    var id: String { url.path }
    var name: String
    var url: URL
    var notes: String
    var isUnfiled: Bool
    var isSubfolder: Bool = false
    var days: [Day]
    var children: [Project] = []

    var childrenOrNil: [Project]? { children.isEmpty ? nil : children }
    /// Every receipt in this folder and all its subfolders.
    var receipts: [Receipt] { days.flatMap { $0.receipts } + children.flatMap { $0.receipts } }
    var allFolders: [Project] { [self] + children.flatMap { $0.allFolders } }
    var dayNames: Set<String> { Set(days.map { $0.name }).union(children.flatMap { $0.dayNames }) }
    var cardCount: Int { receipts.count }
    var failCount: Int { receipts.filter { !$0.record.ok }.count }
    var totalBytes: Int64 { receipts.filter { $0.record.ok }.reduce(0) { $0 + $1.record.bytes } }
}

// MARK: - Formatting

enum Fmt {
    static let dayFolder: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB_POSIX")
        f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static let iso: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"; return f
    }()
    static let legacy: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"; return f
    }()
    static let longDay: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEEE d MMMM yyyy"; return f
    }()
    static let time: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()
    static let full: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEEE d MMMM yyyy, HH:mm:ss"; return f
    }()

    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
    static func exact(_ b: Int64) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal
        return (f.string(from: NSNumber(value: b)) ?? "\(b)") + " bytes"
    }
    static func dayTitle(_ name: String) -> String {
        if let d = dayFolder.date(from: name) { return longDay.string(from: d) }
        return name
    }
}

// MARK: - Per-file results (what failed and what passed)

struct FileOutcome: Identifiable, Hashable {
    var path: String
    var size: Int64
    var reasons: [String]      // why it failed, e.g. "BACKUP_DRIVE: missing"; empty = verified
    var notes: [String]        // warnings that don't fail it (size differs in an exists-only check)
    var noChecksum: [String] = []   // drives where it was only found by name + size (no checksum)
    var isLoose: Bool { reasons.isEmpty && !noChecksum.isEmpty }
    var id: String { path }
    var folder: String { (path as NSString).deletingLastPathComponent }
    var name: String { (path as NSString).lastPathComponent }
}

struct FolderOutcome: Identifiable, Hashable {
    var folder: String
    var files: [FileOutcome]
    var id: String { folder }
    var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

extension ReceiptRecord {
    /// Every checked file, with the reasons (per drive) it failed. A file passes only if every drive has it.
    var fileOutcomes: [FileOutcome] {
        guard let d = detail else { return [] }
        func rel(_ s: String) -> String {   // "path (card 1 vs drive 2)" → "path"
            if let r = s.range(of: " (", options: .backwards), s.hasSuffix(")") { return String(s[..<r.lowerBound]) }
            return s
        }
        var reasons: [String: [String]] = [:], notes: [String: [String]] = [:], loose: [String: [String]] = [:]
        for dr in d.drives {
            for f in dr.exists_only ?? [] { loose[f, default: []].append(dr.drive) }
            let unlisted = Set(dr.not_in_mhl)
            for m in dr.missing {
                let why = dr.status ?? (unlisted.contains(m) ? "no Silverstack copy found (not in any checksum list)" : "missing")
                reasons[m, default: []].append("\(dr.drive): \(why)")
            }
            for w in dr.wrong_size {
                if existsOnly { notes[rel(w), default: []].append("\(dr.drive): different size") }
                else { reasons[rel(w), default: []].append("\(dr.drive): different size") }
            }
            let missing = Set(dr.missing)
            for m in dr.not_in_mhl where !missing.contains(m) {
                reasons[m, default: []].append("\(dr.drive): not in Silverstack's checksum list")
            }
            for w in dr.mhl_size { reasons[rel(w), default: []].append("\(dr.drive): checksum list size differs") }
        }
        return d.card_files.map { FileOutcome(path: $0.path, size: $0.size, reasons: reasons[$0.path] ?? [],
                                              notes: notes[$0.path] ?? [], noChecksum: loose[$0.path] ?? []) }
    }
}

func groupByFolder(_ files: [FileOutcome]) -> [FolderOutcome] {
    Dictionary(grouping: files, by: \.folder)
        .map { FolderOutcome(folder: $0.key, files: $0.value.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) }
        .sorted { $0.folder.localizedStandardCompare($1.folder) == .orderedAscending }
}
