import SwiftUI
import AppKit
import Carbon

/// Runs a card check: screenshot → find cards → (picker) → card_receipt.py → pop-up.
@MainActor
final class CheckRunner: ObservableObject {
    @Published var busy = false
    /// The latest check's result, docked at the top of the receipts list until dismissed.
    @Published var result: CheckResult?
    let library: Library
    let cards: CardWatcher
    let python = "/usr/bin/python3"

    init(library: Library, cards: CardWatcher) { self.library = library; self.cards = cards }

    var scriptPath: String { bundledScriptPath() }

    /// only: check these cards straight away (the sidebar card buttons); nil = find cards, ask if several.
    func start(only: [String]? = nil) {
        if busy { return }
        busy = true
        result = nil
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("CardReceipt-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let taken: [String] = []   // the screenshot is taken after the result is on screen (see check)
        let script = scriptPath

        Task {
            if let only {
                check(only, shots: taken, tmp: tmp)
                return
            }

            // 2. Which cards are in?
            let out = await Self.run(python, ["-I", script, "--list-cards"])
            let cards = (try? JSONDecoder().decode([CardInfo].self, from: Data(lastLine(out).utf8))) ?? []
            self.cards.cards = cards

            if cards.isEmpty {
                Popup.shared.show(MessagePopupView(icon: "sdcard", title: "No camera card found",
                                                   message: "No exFAT, FAT or UDF card is mounted.",
                                                   onDone: { Popup.shared.close() }), width: 360)
                NSSound(named: "Funk")?.play()
                finish(tmp)
                return
            }
            if cards.count == 1 {
                check([cards[0].name], shots: taken, tmp: tmp)
            } else {
                NSSound(named: "Tink")?.play()
                Popup.shared.show(PickerPopupView(cards: cards, folders: self.cards.folderChoice,
                    onPick: { [weak self] names in self?.check(names, shots: taken, tmp: tmp) },
                    onCancel: { [weak self] in Popup.shared.close(); self?.finish(tmp) }),
                    width: 440,
                    onEscape: { [weak self] in Popup.shared.close(); self?.finish(tmp) })
            }
        }
    }

    /// Check custom folders (not cards) against the ticked drives.
    func start(folders paths: [String]) {
        if busy || paths.isEmpty { return }
        busy = true
        result = nil
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("CardReceipt-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        check(paths.map { ($0 as NSString).lastPathComponent }, shots: [], tmp: tmp, sources: paths)
    }

    private func check(_ cards: [String], shots: [String], tmp: URL, sources: [String] = []) {
        let required = self.cards.requiredDrives
        if required.isEmpty {
            Popup.shared.show(MessagePopupView(icon: "externaldrive.badge.questionmark", title: "Pick your backup drives",
                message: "Tick the drives or folders you offload to under Backup Drives in the Card Receipt window. A \(sources.isEmpty ? "card" : "folder") only passes if every ticked drive has it.",
                onDone: { Popup.shared.close(); AppState.shared.showMain() }), width: 380)
            NSSound(named: "Funk")?.play()
            finish(tmp)
            return
        }
        let outDir = library.todayFolder()
        let projectName = library.label(for: library.activeProject)
        let location = "\(projectName) › \(outDir.lastPathComponent)"
        let chosen = sources.isEmpty
            ? Dictionary(cards.map { ($0, self.cards.folders(for: $0)) }, uniquingKeysWith: { a, _ in a }) : [:]
        Popup.shared.show(ProgressPopupView(cards: cards, folders: chosen, drives: required, project: location),
                          width: 340, onEscape: {}, corner: true)

        var args = ["-I", scriptPath, "--out-dir", outDir.path, "--quiet", "--json"]
        if sources.isEmpty {
            for c in cards {
                args += ["--card", c]
                for f in chosen[c] ?? [] { args += ["--folder", "/Volumes/\(c)/\(f)"] }
            }
        } else {
            for s in sources { args += ["--source", s] }
            if UserDefaults.standard.bool(forKey: "customExistsOnly") { args.append("--exists-only") }
            appLog("Custom location check: \(sources.joined(separator: " | "))")
        }
        args.append("--no-screenshot")
        if library.activeProject != nil { args += ["--project", projectName] }
        if library.rehash { args.append("--rehash") }
        for d in required { args += ["--drive", d] }

        Task {
            let out = await Self.run(python, args)
            var receipts: [Receipt] = []
            if let obj = try? JSONSerialization.jsonObject(with: Data(lastLine(out).utf8)) as? [String: Any],
               let results = obj["results"] as? [[String: Any]] {
                for r in results {
                    if let path = r["json_path"] as? String,
                       let rec = Library.loadReceipt(json: URL(fileURLWithPath: path)) { receipts.append(rec) }
                }
            }
            library.reload()

            if receipts.isEmpty {
                Popup.shared.show(MessagePopupView(icon: "exclamationmark.triangle.fill", title: "Check didn't run",
                    message: sources.isEmpty ? "Card Receipt couldn't check the card. Make sure the card and drives are mounted and try again." : "Card Receipt couldn't check that folder. Make sure it and the drives are still there and try again.",
                    onDone: { Popup.shared.close() }), width: 380)
                NSSound(named: "Basso")?.play()
            } else {
                let allOK = receipts.allSatisfy { $0.record.ok }
                NSSound(named: allOK ? "Glass" : "Basso")?.play()
                // Open the receipt in the window, put the result pop-up on top, then photograph
                // the screen so the screenshot shows the confirmation itself.
                let canShoot = CGPreflightScreenCaptureAccess()
                Popup.shared.close()   // the progress pop-up
                AppState.shared.showMain(selecting: receipts.first)
                withAnimation(.spring(duration: 0.35)) {
                    result = CheckResult(receipts: receipts, location: location, screenshotSaved: canShoot)
                }
                AppState.shared.catalogs.afterCheck(drives: self.cards.requiredDrives.filter { d in
                    self.cards.drives.contains { $0.name == d } })
                if canShoot {
                    try? await Task.sleep(nanoseconds: 900_000_000)   // let the window finish drawing
                    await attachScreenshot(to: receipts, tmp: tmp)
                }
            }
            finish(tmp)
        }
    }

    /// Screenshot every display and file it with each receipt (<receipt>.png, _display2.png …).
    private func attachScreenshot(to receipts: [Receipt], tmp: URL) async {
        let fm = FileManager.default
        let shots = (1...max(1, NSScreen.screens.count)).map { tmp.appendingPathComponent("confirm\($0).png").path }
        _ = await Self.run("/usr/sbin/screencapture", ["-x"] + shots)
        let taken = shots.filter { ((try? fm.attributesOfItem(atPath: $0)[.size] as? Int) ?? 0) ?? 0 > 0 }
        guard !taken.isEmpty else { appLog("Confirmation screenshot failed (nothing captured)"); return }
        for r in receipts {
            guard let json = r.jsonURL else { continue }
            let base = json.deletingPathExtension()
            var names: [String] = []
            for (i, s) in taken.enumerated() {
                let dst = URL(fileURLWithPath: base.path + (i == 0 ? ".png" : "_display\(i + 1).png"))
                try? fm.removeItem(at: dst)
                if (try? fm.copyItem(at: URL(fileURLWithPath: s), to: dst)) != nil { names.append(dst.lastPathComponent) }
            }
            if let data = try? Data(contentsOf: json),
               var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                obj["screenshots"] = names
                if let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                    try? out.write(to: json)
                }
            }
        }
        let selected = library.selectedReceiptID
        library.reload()
        library.selectedReceiptID = selected
    }

    private func finish(_ tmp: URL) {
        try? FileManager.default.removeItem(at: tmp)
        busy = false
    }

    private func lastLine(_ s: String) -> String {
        s.split(separator: "\n").last.map(String.init) ?? ""
    }

    nonisolated static func run(_ exe: String, _ args: [String]) async -> String {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: ""); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }
}

struct CheckResult: Identifiable {
    let id = UUID()
    let receipts: [Receipt]
    let location: String
    let screenshotSaved: Bool
}

// MARK: - Global hotkey (default ⌃⌥⌘E, set in Settings) — works from any app, no extra permissions.

final class HotKey {
    private var ref: EventHotKeyRef?
    /// false if macOS refused it (another app already has this shortcut).
    private(set) var ok = false
    nonisolated(unsafe) private static var handlers: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var installed = false

    init(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        HotKey.handlers[id] = handler
        if !HotKey.installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                HotKey.handlers[hk.id]?()
                return noErr
            }, 1, &spec, nil, nil)
            HotKey.installed = true
        }
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x43525054), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        ok = status == noErr && ref != nil
    }

    deinit { if let ref { UnregisterEventHotKey(ref) } }
}
