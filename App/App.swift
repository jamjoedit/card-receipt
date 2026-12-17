import SwiftUI
import AppKit
import Carbon

@MainActor
final class AppState {
    static let shared = AppState()
    let library = Library()
    let cards = CardWatcher()
    let updater = Updater()
    lazy var runner = CheckRunner(library: library, cards: cards)
    lazy var catalogs = CatalogStore(library: library)
    let shortcut = ShortcutStore()
    private var mainWindow: NSWindow?

    func showMain(selecting receipt: Receipt? = nil) {
        if let r = receipt { library.select(r) }
        if mainWindow == nil {
            let root = ContentView().environmentObject(library).environmentObject(runner).environmentObject(cards)
                .environmentObject(updater).environmentObject(catalogs)
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []   // the window sets the size; SwiftUI fills it
            let w = NSWindow(contentViewController: host)
            w.contentMinSize = NSSize(width: 980, height: 600)
            w.title = "Card Receipt"
            w.styleMask.insert([.resizable, .miniaturizable, .closable])
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 1200, height: 760))
            w.center()
            w.setFrameAutosaveName("CardReceiptMain")
            mainWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            let state = AppState.shared
            state.shortcut.register()
            state.showMain()
            let allowed = CGPreflightScreenCaptureAccess()
            appLog("Launch: screen recording preflight=\(allowed) app=\(Bundle.main.bundlePath)")
            if !allowed { CGRequestScreenCaptureAccess() }
            OffloadTrigger.installScript()
            if let note = Library.switchedNotice {
                Library.switchedNotice = nil
                Popup.shared.show(MessagePopupView(icon: "lock.shield", title: "This Mac has its own receipts",
                    message: note, onDone: { Popup.shared.close() }), width: 400)
            }
            state.updater.runner = state.runner
            state.updater.start()
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                   object: nil, queue: .main) { _ in
                Task { @MainActor in await AppState.shared.updater.check(userAsked: false) }
            }
        }
    }

    /// cardreceipt://offload-finished?path=… from the Silverstack post-step script.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for u in urls { OffloadTrigger.shared.handle(u) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { AppState.shared.showMain() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct CardReceiptApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(AppState.shared.library)
                .environmentObject(AppState.shared.runner)
                .environmentObject(AppState.shared.cards)
        } label: {
            Image(nsImage: menuBarLogo)
        }
        Settings {
            SettingsView().environmentObject(AppState.shared.library).environmentObject(AppState.shared.updater)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Card Receipt") { showAbout() }
                Button("Check for Updates…") { checkForUpdatesFromMenu() }
            }
            CommandMenu("Receipts") {
                CheckNowMenuButton()
                Divider()
                RecentReceiptsMenu().environmentObject(AppState.shared.library)
                DrivesMenu().environmentObject(AppState.shared.cards)
                Divider()
                Button("Drive Catalogues…") { CatalogWindow.show() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
            }
            CommandGroup(after: .newItem) {
                CheckNowMenuButton()
                Button("Show Receipts Window") { AppState.shared.showMain() }
                    .keyboardShortcut("0", modifiers: [.command])
            }
        }
    }
}

struct MenuContent: View {
    @ObservedObject private var shortcut = AppState.shared.shortcut
    @EnvironmentObject var lib: Library
    @EnvironmentObject var runner: CheckRunner
    @EnvironmentObject var cardsW: CardWatcher
    var body: some View {
        Button(runner.busy ? "Checking…" : "Check Card Now   \(shortcut.display)") { runner.start() }
            .disabled(runner.busy)
        ForEach(cardsW.cards) { c in
            let f = cardsW.folders(for: c.name)
            Button("    Check \(c.name)" + (f.isEmpty ? "" : "  (only \(f.joined(separator: ", ")))")) {
                runner.start(only: [c.name])
            }
            .disabled(runner.busy)
        }
        Button("Check Custom Location…") { CustomLocation.chooseAndCheck() }
            .disabled(runner.busy)
        Button("Drive Catalogues…") { CatalogWindow.show() }
        Divider()
        RecentReceiptsMenu()
        DrivesMenu()
        Menu("Saving to: \(lib.label(for: lib.activeProject))") {
            ForEach(lib.allFolders.filter { !$0.isUnfiled }) { p in
                Button((p.id == lib.activeProjectID ? "✓ " : "    ") + lib.label(for: p)) { lib.activeProjectID = p.id }
            }
            Divider()
            Button("None (Unfiled)") { lib.activeProjectID = nil }
        }
        Divider()
        Button("Open Receipts Window…") { AppState.shared.showMain() }
        Button("Change Receipts Folder…") { ReceiptsLocation.choose(lib) }
        SettingsLink { Text("Settings…") }
            .simultaneousGesture(TapGesture().onEnded { NSApp.activate(ignoringOtherApps: true) })
        Button("About Card Receipt") { showAbout() }
        Button("Check for Updates…") { checkForUpdatesFromMenu() }
        Divider()
        Button("Quit Card Receipt") { NSApp.terminate(nil) }
    }
}

/// The 12 newest receipts across every project; choosing one opens it in the main window.
struct RecentReceiptsMenu: View {
    @EnvironmentObject var lib: Library
    private static let when: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE d MMM, HH:mm"; return f
    }()
    var body: some View {
        let recent = lib.projects.flatMap { $0.receipts }.sorted { $0.date > $1.date }.prefix(12)
        Menu("Recent Receipts") {
            if recent.isEmpty { Text("No receipts yet") }
            ForEach(Array(recent)) { r in
                let where_ = r.record.project.isEmpty ? "Unfiled" : r.record.project
                Button("\(r.record.ok ? "✅" : "❌")  \(r.record.card)  ·  \(Self.when.string(from: r.date))  ·  \(where_)") {
                    AppState.shared.showMain(selecting: r)
                }
            }
            if !recent.isEmpty {
                Divider()
                Button("Show All Receipts…") { AppState.shared.showMain() }
            }
        }
    }
}

/// Tick or untick the backup drives every card must be on.
struct DrivesMenu: View {
    @EnvironmentObject var cardsW: CardWatcher
    var body: some View {
        let missing = cardsW.missingDrives
        Menu("Backup Drives (\(cardsW.requiredDrives.count) ticked)" + (missing.isEmpty ? "" : " ⚠️")) {
            Text("Every ticked drive and folder must have the card")
            ForEach(cardsW.drives) { d in
                Toggle("\(d.name)   \(Fmt.bytes(d.free ?? 0)) free", isOn: Binding(
                    get: { cardsW.isRequired(d.name) }, set: { _ in cardsW.toggleDrive(d.name) }))
            }
            ForEach(missing.filter { !CardWatcher.isFolder($0) }, id: \.self) { name in
                Toggle("⚠️ \(name)  (not plugged in)", isOn: Binding(
                    get: { cardsW.isRequired(name) }, set: { _ in cardsW.toggleDrive(name) }))
            }
            ForEach(cardsW.allBackupFolders, id: \.self) { f in
                Toggle((CardWatcher.folderExists(f) ? "📁 " : "⚠️ ") + f, isOn: Binding(
                    get: { cardsW.isRequired(f) }, set: { _ in cardsW.toggleDrive(f) }))
            }
            Divider()
            Button("Add Backup Folder…") { cardsW.addBackupFolder() }
            Button("Look for Drives Again") { cardsW.refresh() }
        }
    }
}

@MainActor
func showAbout() {
    NSApp.activate(ignoringOtherApps: true)
    let credits = NSAttributedString(
        string: "Developed by Joe Jamieson\n\nChecks every file on a camera card against your Silverstack backups (name, exact size and ASC MHL checksum list) before you erase it, and keeps a receipt for every card.\n\nShortcut: \(AppState.shared.shortcut.display) from any app (change it in Settings).\nReceipts: \(AppState.shared.library.rootPath)",
        attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
}

/// Small version of the app logo for the menu bar: a seal in the menu bar's text colour
/// (black or white to match light/dark) with the green tick.
let menuBarLogo: NSImage = {
    let size = NSSize(width: 18, height: 18)
    let img = NSImage(size: size, flipped: false) { rect in
        let seal = NSImage(systemSymbolName: "seal.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.labelColor])))
        if let seal {
            let s = seal.size
            seal.draw(in: NSRect(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2, width: s.width, height: s.height))
        }
        let green = NSColor(red: 0.16, green: 0.78, blue: 0.40, alpha: 1)
        let tick = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .black)
                .applying(NSImage.SymbolConfiguration(paletteColors: [green])))
        if let tick {
            let s = tick.size
            tick.draw(in: NSRect(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2, width: s.width, height: s.height))
        }
        return true
    }
    img.isTemplate = false
    img.accessibilityDescription = "Card Receipt"
    return img
}()

@MainActor
func checkForUpdatesFromMenu() {
    Task { await checkForUpdatesNow() }
}

@MainActor
func checkForUpdatesNow() async {
    let u = AppState.shared.updater
    await u.check(userAsked: true)
    if let a = u.available {
        Popup.shared.show(MessagePopupView(icon: "arrow.down.circle", title: "Update ready: build \(a.build)",
            message: (a.notes ?? "") + "\n\nCard Receipt will install it and reopen.",
            onDone: { Popup.shared.close(); u.install() }), width: 380)
    } else {
        Popup.shared.show(MessagePopupView(icon: "checkmark.circle", title: "No update",
            message: u.status, onDone: { Popup.shared.close() }), width: 360)
    }
}
