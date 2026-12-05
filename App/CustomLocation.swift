import SwiftUI
import AppKit

/// "Check Custom Location": verify any folder (a roll on a shuttle drive, a sound folder, a copy
/// on this Mac…) against the ticked backup drives, the same way a card is checked.
@MainActor
enum CustomLocation {
    static let maxRecent = 6

    static var folder: String {
        get { UserDefaults.standard.string(forKey: "customFolder") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "customFolder"); remember(newValue) }
    }

    static var recent: [String] {
        UserDefaults.standard.stringArray(forKey: "customRecent") ?? []
    }

    static func remember(_ path: String) {
        guard !path.isEmpty else { return }
        var r = recent.filter { $0 != path }
        r.insert(path, at: 0)
        UserDefaults.standard.set(Array(r.prefix(maxRecent)), forKey: "customRecent")
    }

    /// Shows a folder picker; returns the chosen folder's path.
    static func choose() -> String? {
        let p = NSOpenPanel()
        p.title = "Check Custom Location"
        p.message = "Choose the folder to verify against your ticked backup drives."
        p.prompt = "Choose"
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.canCreateDirectories = false
        if !folder.isEmpty { p.directoryURL = URL(fileURLWithPath: folder).deletingLastPathComponent() }
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let url = p.url else { return nil }
        folder = url.path
        return url.path
    }

    static func chooseAndCheck() {
        if let path = choose() { AppState.shared.runner.start(folders: [path]) }
    }

    static func exists(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    /// "DRIVE › … › FOLDER" style label for where a folder lives.
    static func whereLabel(_ path: String) -> String {
        let parts = URL(fileURLWithPath: path).deletingLastPathComponent().pathComponents
        if parts.count >= 3, parts[1] == "Volumes" {
            let rest = parts.dropFirst(3)
            return ([parts[2]] + (rest.count > 1 ? ["…", rest.last!] : Array(rest))).joined(separator: " › ")
        }
        return (path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

struct CustomLocationView: View {
    @EnvironmentObject var runner: CheckRunner
    @AppStorage("customFolder") private var folder = ""
    @AppStorage("customExistsOnly") private var existsOnly = false
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if folder.isEmpty {
                Button { _ = CustomLocation.choose() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.plus").font(.title3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Choose Folder…").font(.headline)
                            Text("or drop one here").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8).padding(.horizontal, 10)
                    .contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 9).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.5)))
                }
                .buttonStyle(.plain)
            } else {
                let ok = CustomLocation.exists(folder)
                HStack(spacing: 8) {
                    Image(systemName: ok ? "folder.fill" : "folder.badge.minus")
                        .font(.title3).foregroundStyle(ok ? Color.accentColor : Color.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text((folder as NSString).lastPathComponent).font(.system(size: 13, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        Text(ok ? CustomLocation.whereLabel(folder) : "Not available: is the drive plugged in?")
                            .font(.caption).foregroundStyle(ok ? Color.secondary : Color.orange)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .help(folder)
                    Spacer(minLength: 0)
                    Menu {
                        Button("Choose Another Folder…") { _ = CustomLocation.choose() }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
                            .disabled(!ok)
                        let recent = CustomLocation.recent.filter { $0 != folder }
                        if !recent.isEmpty {
                            Divider()
                            Section("Recent") {
                                ForEach(recent, id: \.self) { p in
                                    Button((p as NSString).lastPathComponent + "  —  " + CustomLocation.whereLabel(p)) {
                                        CustomLocation.folder = p
                                    }
                                }
                            }
                        }
                        Divider()
                        Button("Clear") { folder = "" }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(dropTargeted ? 0.10 : 0.05)))

                Button { runner.start(folders: [folder]) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                        Text(runner.busy ? "Checking…" : "Check Folder").font(.headline)
                        Spacer()
                    }
                    .padding(.vertical, 8).padding(.horizontal, 12)
                    .foregroundStyle(.white)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.gradient))
                    .opacity(runner.busy || !ok ? 0.5 : 1)
                }
                .buttonStyle(.plain)
                .disabled(runner.busy || !ok)
                .help("Verify every file in this folder against the ticked backup drives")
            }

            Toggle(isOn: $existsOnly) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Only check files exist").font(.callout)
                    Text(existsOnly ? "Passes if every file is on each drive. No checksum list needed."
                         : "Off: files must match Silverstack's checksum list. Any without one are looked for by name and size and shown in orange.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch).controlSize(.small)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first(where: { CustomLocation.exists($0.path) }) else { return false }
            CustomLocation.folder = u.path
            folder = u.path
            return true
        } isTargeted: { dropTargeted = $0 }
    }
}
