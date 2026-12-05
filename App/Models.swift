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
