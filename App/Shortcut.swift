import SwiftUI
import AppKit
import Carbon

/// The "Check Card Now" keyboard shortcut that works from any app. Default ⌃⌥⌘E; changeable in Settings.
@MainActor
final class ShortcutStore: ObservableObject {
    static let defaultCode = UInt32(kVK_ANSI_E)
    static let defaultMods = UInt32(cmdKey | optionKey | controlKey)
    static let defaultLabel = "E"

    @Published private(set) var keyCode: UInt32
    @Published private(set) var modifiers: UInt32
    @Published private(set) var keyLabel: String
    private var hotKey: HotKey?

    init() {
        let d = UserDefaults.standard
        keyCode = (d.object(forKey: "hotkeyCode") as? Int).map(UInt32.init) ?? Self.defaultCode
        modifiers = (d.object(forKey: "hotkeyMods") as? Int).map(UInt32.init) ?? Self.defaultMods
        keyLabel = d.string(forKey: "hotkeyLabel") ?? Self.defaultLabel
    }

    var display: String { Self.symbols(modifiers) + keyLabel }
    var isDefault: Bool { keyCode == Self.defaultCode && modifiers == Self.defaultMods }

    static func symbols(_ m: UInt32) -> String {
        (m & UInt32(controlKey) != 0 ? "⌃" : "") + (m & UInt32(optionKey) != 0 ? "⌥" : "")
            + (m & UInt32(shiftKey) != 0 ? "⇧" : "") + (m & UInt32(cmdKey) != 0 ? "⌘" : "")
    }

    /// Turns the shortcut on (at launch, and after recording).
    func register() {
        hotKey = nil   // unregisters the old one
        hotKey = HotKey(id: 1, keyCode: keyCode, modifiers: modifiers) {
            Task { @MainActor in AppState.shared.runner.start() }
        }
        if hotKey?.ok != true { appLog("Shortcut: couldn't register \(display)") }
    }

    /// Off while a new shortcut is being recorded, so pressing the current one doesn't start a check.
    func pause() { hotKey = nil }

    /// Saves and turns on a new shortcut. Returns a message if it can't be used (and keeps the old one).
    func set(code: UInt32, mods: UInt32, label: String) -> String? {
        let old = (keyCode, modifiers, keyLabel)
        keyCode = code; modifiers = mods; keyLabel = label
        register()
        guard hotKey?.ok == true else {
            (keyCode, modifiers, keyLabel) = old
            register()
            return "macOS wouldn't accept \(Self.symbols(mods) + label) (something else may be using it). Try a different one."
        }
        let d = UserDefaults.standard
        d.set(Int(code), forKey: "hotkeyCode"); d.set(Int(mods), forKey: "hotkeyMods"); d.set(label, forKey: "hotkeyLabel")
        appLog("Shortcut: now \(display)")
        return nil
    }

    func reset() { _ = set(code: Self.defaultCode, mods: Self.defaultMods, label: Self.defaultLabel) }

    // MARK: Reading a key press

    static func carbonMods(_ f: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        if f.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }

    static let specialKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]
    static func isFunctionKey(_ code: Int) -> Bool { (specialKeys[code] ?? "").hasPrefix("F") }

    static func label(for e: NSEvent) -> String {
        if let s = specialKeys[Int(e.keyCode)] { return s }
        return (e.charactersIgnoringModifiers ?? "?").uppercased()
    }

    /// nil = fine; otherwise why it can't be used.
    static func problem(code: Int, mods: UInt32) -> String? {
        if isFunctionKey(code) { return nil }
        let main = mods & UInt32(controlKey | optionKey | cmdKey)
        let count = [controlKey, optionKey, shiftKey, cmdKey].filter { mods & UInt32($0) != 0 }.count
        if main == 0 || count < 2 {
            return "Use at least two modifier keys (like ⌃⌥⌘ or ⌥⌘) so it doesn't clash with other apps' shortcuts."
        }
        return nil
    }
}

/// Click, then press the new shortcut. Esc cancels.
struct ShortcutRecorder: View {
    @ObservedObject var store = AppState.shared.shortcut
    @State private var recording = false
    @State private var held: UInt32 = 0
    @State private var message: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                Button { recording ? stop() : start() } label: {
                    Text(recording ? (held == 0 ? "Press new shortcut…" : ShortcutStore.symbols(held) + "…") : store.display)
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .frame(minWidth: 130)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.bordered)
                .tint(recording ? .accentColor : nil)
                .help(recording ? "Press the keys you want, or Esc to cancel" : "Click, then press a new shortcut")
                if !store.isDefault && !recording {
                    Button("Reset") { store.reset(); message = nil }.controlSize(.small)
                        .help("Back to ⌃⌥⌘E")
                }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
                    .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { if recording { stop() } }
    }

    func start() {
        message = nil; held = 0; recording = true
        store.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            if e.type == .flagsChanged { held = ShortcutStore.carbonMods(e.modifierFlags); return nil }
            let mods = ShortcutStore.carbonMods(e.modifierFlags)
            if Int(e.keyCode) == kVK_Escape && mods == 0 { stop(); return nil }
            if let p = ShortcutStore.problem(code: Int(e.keyCode), mods: mods) {
                message = p; return nil   // keep listening
            }
            message = store.set(code: UInt32(e.keyCode), mods: mods, label: ShortcutStore.label(for: e))
            finish()
            return nil
        }
    }

    func stop() { finish(); store.register() }

    private func finish() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil; recording = false; held = 0
    }
}

/// "Check Card Now  (⌃⌥⌘E)" menu item that follows the chosen shortcut.
struct CheckNowMenuButton: View {
    @ObservedObject var shortcut = AppState.shared.shortcut
    var body: some View {
        Button("Check Card Now  (\(shortcut.display))") { AppState.shared.runner.start() }
    }
}
