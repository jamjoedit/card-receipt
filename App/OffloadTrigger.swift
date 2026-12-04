import SwiftUI
import AppKit

/// Handles `cardreceipt://offload-finished?path=…&path=…`, sent by the Silverstack post-step
/// script (CardReceipt-PostStep.lua) when an offload finishes. Each path is a folder that was
/// written; we walk up from it to the roll's `ascmhl` folder, read which card the MHL says it's a
/// backup of, and if that card is still mounted, run the check on it.
@MainActor
final class OffloadTrigger {
    static let shared = OffloadTrigger()

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "autoCheckOffload") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoCheckOffload") }
    }

    private var pending: [String] = []
    private var debounce: Task<Void, Never>?
    private var lastRun: [String: Date] = [:]

    func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "cardreceipt" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let paths = items.filter { $0.name == "path" }.compactMap { $0.value }
        appLog("Silverstack trigger \(url.host ?? ""): \(paths.count) folder(s): \(paths.prefix(3).joined(separator: " | "))")

        if paths.isEmpty {
            // Silverstack's "Run Script in Test Mode" sends no real folders: confirm the link works.
            Popup.shared.show(MessagePopupView(icon: "link.circle.fill", title: "Silverstack is connected",
                message: "Card Receipt received the signal from Silverstack's post step. After a real offload it will check the card automatically.",
                onDone: { Popup.shared.close() }), width: 380)
            NSSound(named: "Tink")?.play()
            return
        }
        guard Self.enabled else { appLog("Auto-check after offload is off; ignoring trigger."); return }

        // An offload to several drives can report more than once: gather for a few seconds.
        pending += paths
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
            let paths = pending
            pending = []
            await process(paths)
        }
    }

    private func process(_ paths: [String]) async {
        let state = AppState.shared
        let found = await Task.detached(priority: .userInitiated) {
            Self.cardNames(for: paths)
        }.value
        appLog("Offload trigger: MHL says card(s) \(found.sorted().joined(separator: ", "))")

        await state.cards.refreshNow()
        let mounted = Set(state.cards.cards.map { $0.name })
        let now = Date()
        let toCheck = found.filter { mounted.contains($0) && now.timeIntervalSince(lastRun[$0] ?? .distantPast) > 120 }.sorted()

        if toCheck.isEmpty {
            let why: String
            if found.isEmpty {
                why = "Card Receipt couldn't find an ASC MHL record in the offloaded folders, so it can't tell which card this was."
            } else if found.allSatisfy({ !mounted.contains($0) }) {
                why = "\(found.sorted().joined(separator: ", ")) isn't mounted any more, so there's nothing to check."
            } else {
                return   // just checked these cards; this is a repeat signal
            }
            Popup.shared.show(MessagePopupView(icon: "info.circle.fill", title: "Offload finished",
                message: why, onDone: { Popup.shared.close() }), width: 380)
            return
        }

        // Wait for any check that's already running.
        var waited = 0
        while state.runner.busy && waited < 600 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            waited += 2
        }
        for c in toCheck { lastRun[c] = Date() }
        appLog("Offload trigger: checking \(toCheck.joined(separator: ", "))")
        state.runner.start(only: toCheck)
    }

    /// Card names the MHLs of these folders' rolls say they're backups of ("/Volumes/<CARD>/…").
    nonisolated static func cardNames(for paths: [String]) -> Set<String> {
        let fm = FileManager.default
        var names = Set<String>()
        var rollsSeen = Set<String>()
        for p in paths {
            var url = URL(fileURLWithPath: p)
            for _ in 0..<12 {
                let mhlDir = url.appendingPathComponent("ascmhl")
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: mhlDir.path, isDirectory: &isDir), isDir.boolValue {
                    if rollsSeen.insert(url.path).inserted { names.formUnion(cardNamesInRoll(mhlDir)) }
                    break
                }
                let parent = url.deletingLastPathComponent()
                if parent.path == url.path || parent.path == "/Volumes" || parent.path == "/" { break }
                url = parent
            }
        }
        return names
    }

    /// Reads the newest MHL generation's "backup of …" comment.
    nonisolated static func cardNamesInRoll(_ mhlDir: URL) -> Set<String> {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: mhlDir.path)) ?? [])
            .filter { $0.hasSuffix(".mhl") }.sorted()
        guard let newest = files.last,
              let h = FileHandle(forReadingAtPath: mhlDir.appendingPathComponent(newest).path) else { return [] }
        defer { try? h.close() }
        let text = String(decoding: h.readData(ofLength: 16384), as: UTF8.self)
        guard let start = text.range(of: "backup of ") else { return [] }
        var sources = String(text[start.upperBound...])
        if let end = sources.range(of: " to /Volumes/") { sources = String(sources[..<end.lowerBound]) }
        var names = Set<String>()
        let rx = try! NSRegularExpression(pattern: "/Volumes/([^/,\\]\\[]+)/")
        for m in rx.matches(in: sources, range: NSRange(sources.startIndex..., in: sources)) {
            if let r = Range(m.range(at: 1), in: sources) { names.insert(String(sources[r])) }
        }
        return names
    }

    /// Where the post-step script is kept for Silverstack to point at.
    static var installedScriptURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Card Receipt", isDirectory: true)
            .appendingPathComponent("CardReceipt-PostStep.lua")
    }

    /// Silverstack's own Scripts folders (it lists post-step scripts from there).
    static var silverstackScriptFolders: [URL] {
        let pomfort = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pomfort", isDirectory: true)
        return ["SilverstackLab9", "SilverstackXT9"].map {
            pomfort.appendingPathComponent($0, isDirectory: true).appendingPathComponent("Scripts", isDirectory: true)
        }.filter { FileManager.default.fileExists(atPath: $0.deletingLastPathComponent().path) }
    }

    /// Copies the bundled script into Silverstack's Scripts folder(s) and Application Support,
    /// keeping them up to date on every launch.
    static func installScript() {
        guard let src = Bundle.main.url(forResource: "CardReceipt-PostStep", withExtension: "lua"),
              let data = try? Data(contentsOf: src) else { return }
        let fm = FileManager.default
        let targets = [installedScriptURL] + silverstackScriptFolders.map { $0.appendingPathComponent("CardReceipt-PostStep.lua") }
        for dst in targets {
            try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? Data(contentsOf: dst)) != data { try? data.write(to: dst) }
        }
    }
}

struct SilverstackSettings: View {
    @State private var enabled = OffloadTrigger.enabled
    var body: some View {
        Section("Silverstack") {
            Toggle("Check the card automatically when a Silverstack offload finishes", isOn: $enabled)
                .onChange(of: enabled) { _, v in OffloadTrigger.enabled = v }
            LabeledContent("Post-step script") {
                Text(OffloadTrigger.installedScriptURL.path).font(.caption).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle)
            }
            HStack {
                Button("Show Script in Finder") {
                    OffloadTrigger.installScript()
                    NSWorkspace.shared.activateFileViewerSelecting([OffloadTrigger.installedScriptURL])
                }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(OffloadTrigger.installedScriptURL.path, forType: .string)
                }
            }
            Text("Card Receipt also puts it in Silverstack's own Scripts folder, so it's listed as “CardReceipt-PostStep” when you add a Lua Script post step.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
