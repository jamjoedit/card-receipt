import SwiftUI
import AppKit

/// Choosing where this Mac keeps its projects and receipts, optionally moving what's there now.
@MainActor
enum ReceiptsLocation {
    /// "Dropbox (backed up)", "iCloud Drive (backed up)", "external drive" or "this Mac only".
    static func kind(of path: String) -> String {
        if path.contains("/Library/CloudStorage/Dropbox") { return "In Dropbox: backed up and synced" }
        if path.contains("/Library/Mobile Documents/") { return "In iCloud Drive: backed up and synced" }
        if path.hasPrefix("/Volumes/") { return "On an external drive" }
        return "On this Mac only (not backed up by Dropbox)"
    }

    static func choose(_ lib: Library) {
        let p = NSOpenPanel()
        p.title = "Receipts Folder"
        p.message = "Choose where this Mac keeps its projects and receipts."
        p.prompt = "Use This Folder"
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.directoryURL = lib.rootURL.deletingLastPathComponent()
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let url = p.url else { return }
        let new = url.standardizedFileURL.path
        let old = lib.rootURL.standardizedFileURL.path
        if new == old { return }

        if let o = Library.owner(of: new), o.id != Library.machineID {
            alert("That folder belongs to \(o.name)",
                  "Each Mac keeps its own receipts, so this Mac can't use another Mac's folder. Choose or create a different folder.")
            return
        }
        if old.hasPrefix(new + "/") {
            alert("Choose a different folder",
                  "“\(url.lastPathComponent)” contains the current receipts folder. Choose or create a separate folder.")
            return
        }
        if new.hasPrefix(old + "/") {
            alert("Choose a folder outside the current one",
                  "The new receipts folder can't be inside “\(lib.rootURL.lastPathComponent)”.")
            return
        }

        let items = lib.movableItems()
        guard !items.isEmpty else { lib.relocate(to: new, moving: false); return }
        let a = NSAlert()
        a.messageText = "Move your projects and receipts too?"
        a.informativeText = "“\(lib.rootURL.lastPathComponent)” holds \(items.count) item\(items.count == 1 ? "" : "s") "
            + "(projects and dated folders). Move them into “\(url.lastPathComponent)”, or leave them where they are "
            + "and start using the new folder?"
        a.addButton(withTitle: "Move Them")
        a.addButton(withTitle: "Leave Them")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: lib.relocate(to: new, moving: true)
        case .alertSecondButtonReturn: lib.relocate(to: new, moving: false)
        default: return
        }
    }

    static func alert(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }
}

/// The receipts-folder controls (Settings and the sidebar's menu).
struct ReceiptsLocationView: View {
    @EnvironmentObject var lib: Library
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(lib.rootURL.lastPathComponent).font(.headline)
                    Text(lib.rootPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle)
                }
            }
            Label(ReceiptsLocation.kind(of: lib.rootPath), systemImage: lib.rootPath.contains("CloudStorage") || lib.rootPath.contains("Mobile Documents") ? "checkmark.icloud" : "internaldrive")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Change Location…") { ReceiptsLocation.choose(lib) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([lib.rootURL]) }
            }
            Text("Only this Mac uses this folder. Every project is a folder inside it, with a dated folder for each day's receipts.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
