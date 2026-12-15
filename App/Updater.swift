import SwiftUI
import AppKit

/// Updates come from two places, whichever has the newer build:
///   • GitHub Releases of the repo named in Info.plist (CardReceiptGitHubRepo). This works without
///     a login once the repo is public; while it's private the app quietly skips it.
///   • Dropbox: ~/Library/CloudStorage/Dropbox/Card Receipt Updates/ (build.sh drops each build there).
/// The app checks on launch, every minute and when it comes to the front. A newer build is only
/// installed if it's signed with the same private Card Receipt certificate as this one.
@MainActor
final class Updater: ObservableObject {
    struct Latest: Codable {
        var version: String
        var build: Int
        var file: String
        var notes: String?
        var date: String?
        var url: String?        // set for GitHub downloads
        var source: String?     // "GitHub" or "Dropbox" (filled in by the app)
    }

    /// Dropbox › Card Receipt Updates, at the top of Dropbox or one or two folders down.
    static let channel: URL = {
        let dropbox = URL(fileURLWithPath: NSString(string: "~/Library/CloudStorage/Dropbox").expandingTildeInPath,
                          isDirectory: true)
        let name = "Card Receipt Updates"
        let fm = FileManager.default
        var level = [dropbox]
        for _ in 0..<3 {
            for d in level where fm.fileExists(atPath: d.appendingPathComponent(name).appendingPathComponent("latest.json").path) {
                return d.appendingPathComponent(name, isDirectory: true)
            }
            level = level.flatMap { d in
                ((try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.isDirectoryKey],
                                              options: [.skipsHiddenFiles])) ?? []).filter { $0.hasDirectoryPath }
            }
        }
        return dropbox.appendingPathComponent(name, isDirectory: true)
    }()
    static let githubRepo = (Bundle.main.object(forInfoDictionaryKey: "CardReceiptGitHubRepo") as? String) ?? ""
    /// Same signature as the running app (identifier + certificate).
    /// Updates must be Card Receipt signed either by Joe Jamieson's Apple Developer ID (team JB9DT624CU,
    /// notarised builds) or by the original private "Card Receipt Local Signing" certificate.
    static let requirement = #"identifier "local.dit.cardreceipt" and (certificate leaf = H"791ee8e49f173fcbc159a1d1bed6eb048eab1663" or (anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "JB9DT624CU"))"#

    @Published var available: Latest?
    @Published var status = ""
    @Published var installing = false
    @Published var auto: Bool = UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true {
        didSet { UserDefaults.standard.set(auto, forKey: "autoUpdate") }
    }
    @Published var githubReachable: Bool?
    private var timer: Timer?
    private var checking = false
    weak var runner: CheckRunner?

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    var currentBuild: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0 }
    var versionLabel: String { "\(currentVersion) (build \(currentBuild))" }

    func start() {
        Task { await check(userAsked: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in await AppState.shared.updater.check(userAsked: false) }
        }
    }

    private func fromGitHub() async -> Latest? {
        guard !Self.githubRepo.isEmpty,
              let url = URL(string: "https://github.com/\(Self.githubRepo)/releases/latest/download/latest.json") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("CardReceipt-Updater", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              var l = try? JSONDecoder().decode(Latest.self, from: data) else {
            githubReachable = false
            return nil
        }
        githubReachable = true
        l.source = "GitHub"
        if l.url == nil { l.url = "https://github.com/\(Self.githubRepo)/releases/download/build-\(l.build)/\(l.file)" }
        return l
    }

    private func fromDropbox() -> Latest? {
        guard let data = try? Data(contentsOf: Self.channel.appendingPathComponent("latest.json")),
              var l = try? JSONDecoder().decode(Latest.self, from: data) else { return nil }
        l.source = "Dropbox"; l.url = nil
        return l
    }

    func check(userAsked: Bool) async {
        if checking { return }
        checking = true; defer { checking = false }
        let candidates = [await fromGitHub(), fromDropbox()].compactMap { $0 }
        guard let latest = candidates.max(by: { $0.build < $1.build }) else {
            if userAsked { status = "No updates found on GitHub or in Dropbox yet." }
            return
        }
        guard latest.build > currentBuild else {
            available = nil
            if userAsked { status = "You're up to date (\(versionLabel))." }
            return
        }
        available = latest
        status = "Update \(latest.version) (build \(latest.build)) is ready from \(latest.source ?? "?")."
        if auto && !userAsked && !installing && runner?.busy != true {
            install()
        }
    }

    /// Fetches the update, checks its signature, then swaps the app and reopens it.
    func install() {
        guard let latest = available, !installing else { return }
        if runner?.busy == true { status = "Will update after this check finishes."; return }
        let dropboxZip = Self.channel.appendingPathComponent(latest.file)
        if latest.url == nil && !FileManager.default.fileExists(atPath: dropboxZip.path) {
            status = "Waiting for Dropbox to finish syncing build \(latest.build)…"
            return
        }
        installing = true
        status = "Installing build \(latest.build) from \(latest.source ?? "?")…"
        let dest = Bundle.main.bundleURL
        Task {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.appendingPathComponent("CardReceiptUpdate-\(UUID().uuidString)")
            try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            var zip = dropboxZip
            if let s = latest.url, let u = URL(string: s) {
                guard let (file, resp) = try? await URLSession.shared.download(from: u),
                      (resp as? HTTPURLResponse)?.statusCode == 200 else {
                    installing = false
                    status = "Couldn't download build \(latest.build) from GitHub. Will try again."
                    try? fm.removeItem(at: tmp)
                    return
                }
                zip = tmp.appendingPathComponent("update.zip")
                try? fm.moveItem(at: file, to: zip)
            }
            _ = await CheckRunner.run("/usr/bin/ditto", ["-x", "-k", zip.path, tmp.appendingPathComponent("x").path])
            let unpacked = tmp.appendingPathComponent("x")
            let newApp = unpacked.appendingPathComponent("Card Receipt.app")
            let verify = await Self.runStatus("/usr/bin/codesign",
                ["--verify", "--deep", "--strict", "-R=" + Self.requirement, newApp.path])
            guard fm.fileExists(atPath: newApp.path), verify == 0 else {
                installing = false
                status = "Update not installed: it isn't signed by Card Receipt's developer."
                appLog("Update \(latest.build) rejected (verify=\(verify), exists=\(fm.fileExists(atPath: newApp.path)))")
                try? fm.removeItem(at: tmp)
                return
            }
            appLog("Installing update build \(latest.build) over \(dest.path)")
            // Swap once we've quit, then reopen.
            let script = """
            while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
            /bin/rm -rf "$2.old"
            if /bin/mv "$2" "$2.old"; then
              if /bin/mv "$3" "$2"; then /bin/rm -rf "$2.old"; else /bin/mv "$2.old" "$2"; fi
            fi
            /usr/bin/open "$2"
            /bin/rm -rf "$4"
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script, "sh", "\(ProcessInfo.processInfo.processIdentifier)",
                           dest.path, newApp.path, tmp.path]
            try? p.run()
            NSApp.terminate(nil)
        }
    }

    nonisolated static func runStatus(_ exe: String, _ args: [String]) async -> Int32 {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: -1); return }
                p.waitUntilExit()
                cont.resume(returning: p.terminationStatus)
            }
        }
    }
}

/// Settings section and sidebar banner.
struct UpdatesSettings: View {
    @EnvironmentObject var updater: Updater
    var body: some View {
        Section("Updates") {
            LabeledContent("Version", value: updater.versionLabel)
            Toggle("Install updates automatically", isOn: $updater.auto)
            HStack {
                Button("Check Now") { Task { await updater.check(userAsked: true) } }
                if let a = updater.available {
                    Button("Install Build \(a.build) & Reopen") { updater.install() }.disabled(updater.installing)
                }
            }
            if !updater.status.isEmpty { Text(updater.status).font(.callout).foregroundStyle(.secondary) }
            if !Updater.githubRepo.isEmpty {
                LabeledContent("GitHub", value: "\(Updater.githubRepo)" + (updater.githubReachable == true ? "  ✓" : updater.githubReachable == false ? "  (private or offline: using Dropbox)" : ""))
            }
            Text("Updates come from GitHub Releases (once the repo is public) or Dropbox › Card Receipt Updates, and are only installed if they're signed with your Card Receipt certificate.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct UpdateBanner: View {
    @EnvironmentObject var updater: Updater
    var body: some View {
        if let a = updater.available {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update ready: build \(a.build)").font(.callout.bold())
                    if let n = a.notes, !n.isEmpty { Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer(minLength: 0)
                Button(updater.installing ? "Installing…" : "Install") { updater.install() }
                    .controlSize(.small).disabled(updater.installing)
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.blue.opacity(0.12)))
        }
    }
}
