import AppKit

/// Moves files to the Trash. Some folders (cloud storage like Dropbox, or when macOS's privacy
/// controls refuse the app) reject FileManager.trashItem with "you don't have permission to access
/// the Trash"; then Finder is asked to do it instead, which always has access.
enum Trash {
    static func move(_ url: URL) throws {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return
        } catch {
            appLog("Trash: direct move failed for \(url.lastPathComponent): \(error.localizedDescription). Asking Finder.")
            try viaFinder(url, original: error)
        }
    }

    private static func viaFinder(_ url: URL, original: Error) throws {
        let path = url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = NSAppleScript(source: "tell application \"Finder\" to delete (POSIX file \"\(path)\" as alias)")
        var err: NSDictionary?
        script?.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "unknown error"
            appLog("Trash: Finder also failed for \(url.lastPathComponent): \(msg)")
            let code = err[NSAppleScript.errorNumber] as? Int
            if code == -1743 {
                throw NSError(domain: "CardReceipt", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Card Receipt isn't allowed to ask Finder to move files to the Trash. Turn on Finder for Card Receipt in System Settings › Privacy & Security › Automation, then try again."])
            }
            throw original
        }
        appLog("Trash: Finder moved \(url.lastPathComponent) to the Trash")
    }
}
