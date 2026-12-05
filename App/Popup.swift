import SwiftUI
import AppKit

/// A floating panel that appears over ParaShoot without bringing the main window forward.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    var onEscape: (() -> Void)?
}

@MainActor
final class Popup {
    static let shared = Popup()
    private var panel: KeyPanel?

    /// corner: a small notification-style panel in the top-right of the screen that doesn't take focus.
    func show<V: View>(_ view: V, width: CGFloat = 480, onEscape: (() -> Void)? = nil, corner: Bool = false) {
        let p = panel ?? makePanel()
        panel = p
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
        p.contentView = host
        p.onEscape = onEscape ?? { [weak self] in self?.close() }
        let size = host.fittingSize
        p.setContentSize(NSSize(width: width, height: min(size.height, (NSScreen.main?.visibleFrame.height ?? 900) - 80)))
        if corner, let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            p.setFrameTopLeftPoint(NSPoint(x: vf.maxX - p.frame.width - 14, y: vf.maxY - 10))
            p.orderFrontRegardless()   // like a notification: don't take the keyboard from the app in front
        } else {
            p.center()
            p.orderFrontRegardless()
            p.makeKey()
        }
    }

    func close() { panel?.orderOut(nil) }

    private func makePanel() -> KeyPanel {
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                         styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return p
    }
}

// MARK: - Pop-up contents

struct PickerPopupView: View {
    let cards: [CardInfo]
    var folders: [String: [String]] = [:]
    let onPick: ([String]) -> Void
    let onCancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sdcard.fill").font(.title).foregroundStyle(passGreen)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Which card are you erasing?").font(.title3.bold())
                    Text("\(cards.count) cards are in. The screenshot is already taken.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 8)
            VStack(spacing: 8) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { i, c in
                    Button { onPick([c.name]) } label: {
                        HStack(spacing: 12) {
                            Text("\(i + 1)").font(.caption.bold().monospacedDigit())
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(.quaternary))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.name).font(.system(.title3, design: .monospaced).bold())
                                Text("\(c.format) · \(Fmt.bytes(c.size)) card · \(c.device)")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let f = folders[c.name], !f.isEmpty {
                                    Text("Only " + f.joined(separator: ", "))
                                        .font(.caption.bold()).foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .contentShape(Rectangle())
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(KeyEquivalent(Character("\(min(i + 1, 9))")), modifiers: [])
                }
            }
            HStack {
                Button("Check all \(cards.count) cards") { onPick(cards.map { $0.name }) }
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }
}

struct ProgressPopupView: View {
    let cards: [String]
    var folders: [String: [String]] = [:]
    var drives: [String] = []
    let project: String
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(passGreen.gradient).frame(width: 38, height: 38)
                ProgressView().controlSize(.small).tint(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Checking \(cards.joined(separator: ", "))…")
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                let partial = cards.filter { !(folders[$0] ?? []).isEmpty }
                if !partial.isEmpty {
                    Text(partial.map { "\($0): only \((folders[$0] ?? []).joined(separator: ", "))" }.joined(separator: " · "))
                        .font(.caption.bold()).foregroundStyle(.orange).lineLimit(1).truncationMode(.middle)
                }
                Text(drives.isEmpty ? "Against each backup drive" : "Against \(drives.count) drive\(drives.count == 1 ? "" : "s") + checksums")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(drives.joined(separator: ", "))
                Text("Saving to \(project)").font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }
}

struct MessagePopupView: View {
    let icon: String, title: String, message: String
    let onDone: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(.orange)
            Text(title).font(.title3.bold())
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("OK", action: onDone).keyboardShortcut(.defaultAction).controlSize(.large)
        }
        .padding(26)
    }
}

struct ResultPopupView: View {
    let receipts: [Receipt]
    let location: String
    let screenshotSaved: Bool
    let onOpen: (Receipt) -> Void
    let onDone: () -> Void
    /// Docked in the receipts list (narrower): the save location goes on its own line.
    var docked = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(receipts) { r in
                VStack(spacing: 0) {
                    VerdictHeader(record: r.record, date: r.date, compact: true)
                    VStack(alignment: .leading, spacing: 10) {
                        if let drives = r.record.detail?.drives, !drives.isEmpty {
                            ForEach(drives) { d in
                                HStack(spacing: 10) {
                                    Image(systemName: d.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .font(.title3).foregroundStyle(d.ok ? ((d.exists_only ?? []).isEmpty ? passGreen : warnOrange) : failRed)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(d.drive).font(.headline)
                                        if let st = d.status {
                                            Text(st).font(.caption.bold()).foregroundStyle(failRed)
                                        } else {
                                            Text(r.record.existsOnly ? "\(d.matched)/\(r.record.files) files found"
                                                 : "\(d.matched)/\(r.record.files) files match · \(d.mhl_ok)/\(r.record.files) checksummed"
                                                   + ((d.exists_only ?? []).isEmpty ? "" : " · \(d.exists_only!.count) found without checksum"))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        if r.record.isPartial { PartialNote(record: r.record) }
                        if !r.record.ok || r.record.passedWithWarnings {
                            let outs = r.record.fileOutcomes
                            let bad = outs.filter { !$0.reasons.isEmpty }.count
                            let loose = outs.filter { $0.isLoose }.count
                            if !outs.isEmpty {
                                HStack(spacing: 14) {
                                    Label("\(outs.count - bad - loose) verified", systemImage: "checkmark.circle.fill").foregroundStyle(passGreen)
                                    if loose > 0 {
                                        Label("\(loose) no checksum", systemImage: "exclamationmark.triangle.fill").foregroundStyle(warnOrange)
                                    }
                                    if bad > 0 {
                                        Label("\(bad) failed", systemImage: "xmark.circle.fill").foregroundStyle(failRed)
                                    }
                                }
                                .font(.callout.bold())
                            }
                        }
                        ForEach(Array(r.record.problems.prefix(4).enumerated()), id: \.offset) { _, p in
                            Label(p, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout).foregroundStyle(failRed).lineLimit(2)
                        }
                        if r.record.problems.count > 4 {
                            Text("…and \(r.record.problems.count - 4) more").font(.caption).foregroundStyle(failRed)
                        }
                        HStack {
                            Text(Fmt.full.string(from: r.date)).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Open Receipt") { onOpen(r) }
                        }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 14)
                }
                Divider()
            }
            Group {
                if docked {
                    VStack(alignment: .leading, spacing: 10) {
                        savedNote
                        HStack(spacing: 8) { Spacer(); buttons }
                    }
                } else {
                    HStack(spacing: 8) { savedNote; Spacer(); buttons }
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
        }
    }

    private var savedNote: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Saved to \(location)").font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            if !screenshotSaved {
                Text("No screenshot: allow Card Receipt in Screen Recording")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        if readyToErase {
            Button {
                onDone()
                openParaShoot()
            } label: { Label("Open ParaShoot", systemImage: "arrow.up.forward.app") }
            .controlSize(.large)
            .help("Brings ParaShoot to the front. You still press Erase there yourself.")
        }
        Button("Done", action: onDone).keyboardShortcut(.defaultAction).controlSize(.large)
    }

    /// Only when every card passed in full, on drives picked in the app (not a chosen-folders check).
    private var readyToErase: Bool {
        !receipts.isEmpty && receipts.allSatisfy {
            $0.record.ok && !$0.record.isPartial && !$0.record.isFolder && $0.record.drives_required == true
        }
    }
}

/// Brings ParaShoot forward (launching it if needed). It never erases anything itself.
@MainActor
func openParaShoot() {
    let ws = NSWorkspace.shared
    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "io.ottomatic.parashoot").first {
        app.activate()
    } else if let url = ws.urlForApplication(withBundleIdentifier: "io.ottomatic.parashoot") {
        ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Orange box saying which folders were (and weren't) checked.
struct PartialNote: View {
    let record: ReceiptRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Chosen folders only: \((record.folders ?? []).joined(separator: ", "))",
                  systemImage: "folder.fill.badge.gearshape")
                .font(.callout.bold())
            if !(record.skipped ?? []).isEmpty {
                Text("Not checked: \(record.skippedSummary). Erasing the card erases these too.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
    }
}

/// The result card, docked at the bottom of the receipts list after a check.
struct ResultDock: View {
    @EnvironmentObject var runner: CheckRunner
    @EnvironmentObject var lib: Library
    let result: CheckResult
    var body: some View {
        ResultPopupView(receipts: result.receipts, location: result.location,
                        screenshotSaved: result.screenshotSaved,
                        onOpen: { r in lib.select(r) },
                        onDone: { withAnimation(.easeOut(duration: 0.2)) { runner.result = nil } },
                        docked: true)
            .background(.background)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
            .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
