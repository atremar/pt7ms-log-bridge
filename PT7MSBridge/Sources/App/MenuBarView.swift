import SwiftUI
import AppKit
import Combine

/// Observable status surfaced in the menu bar.
@MainActor
final class StatusModel: ObservableObject {
    static let shared = StatusModel()

    enum EngineState {
        case idle
        case watching
        case importing
        case awaitingPermission
        case waitingForSource
        case rumlogNotRunning
        case disabled
        case error
    }

    @Published var state: EngineState = .idle
    @Published var pendingCount: Int = 0
    @Published var importedCount: Int = 0
    @Published var failedCount: Int = 0
    /// History tail snapshot from the store (engines emit only the newest
    /// entries; the status counts still span the full history).
    @Published var entries: [ImportEntry] = []
    @Published var lastImportAt: Date?
    @Published var lastError: String?
    /// Direct probe: is RUMlogNG currently running? (Independent from engine state.)
    @Published var rumlogRunning: Bool = false
    /// The shared TCC automation-permission state (Bridge → RUMlogNG):
    /// nil = not probed yet. Probed at launch and on the 5-s cadence while
    /// RUMlogNG runs and the state is not granted (self-healing once the
    /// user allows; the probe's `name` query never launches RUMlogNG).
    /// Shown in General → RUMlogNG — the engines no longer display it.
    @Published var rumlogAutomationGranted: Bool?
    private var isProbingPermission = false
    /// Set when the autostart launched RUMlogNG during a down-period;
    /// resets when RUMlogNG comes up (loop protection).
    private var autostartLaunched = false

    /// Strong amber for idle / waiting-for-source in `statusDotColor`
    /// (main window status tabs), defined in sRGB for predictable
    /// rendering (calibrated colors render washed-out).
    private static let amber = Color(red: 1.0, green: 0.72, blue: 0.0)

    /// Status-dot color for the main window status tabs: green (target
    /// up), amber (idle / waiting for source), red (target
    /// down/permission), orange (error). The popover header dot shows the
    /// RUMlogNG target state directly (rumlogRunning), not this.
    var statusDotColor: Color {
        switch state {
        case .watching, .importing: return rumlogRunning ? .green : .red
        case .rumlogNotRunning: return .red
        // Green: the permission hold is a target problem — it surfaces red
        // on the RUMlogNG target (popover header, target page, icon). The
        // fldigi stretch itself is healthy and waiting (30.12.2026).
        case .awaitingPermission: return .green
        case .error: return .red
        case .idle, .waitingForSource: return Self.amber
        case .disabled: return .gray
        }
    }

    func refreshTargetStatus() {
        rumlogRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "de.dl2rum.RUMlogNG"
        }
        autostartCheck()
        probeAutomationPermission()
    }

    /// The one shared TCC probe (the Target: RUMlogNG page shows the
    /// result): it runs only while RUMlogNG is up — the `name` query is
    /// TCC-gated only against a running target — and a missing permission
    /// re-probes on the 5-s cadence so granting heals without a restart.
    /// State transitions are logged once (30.12.2026): a denial is silent
    /// in the engines when no records are pending, and the log should
    /// carry the event without spamming the 5-s cadence. The healthy
    /// startup case (nil → granted) stays silent.
    func probeAutomationPermission() {
        guard rumlogRunning, rumlogAutomationGranted != true, !isProbingPermission else { return }
        isProbingPermission = true
        Task { @MainActor in
            let granted = await RumlogImporter.checkAutomationPermission()
            isProbingPermission = false
            if granted == false, !(rumlogAutomationGranted == false) {
                BridgeLog.shared.error("Automation permission missing (denied or prompt timed out).")
            } else if granted == true, rumlogAutomationGranted == .some(false) {
                BridgeLog.shared.info("Automation permission granted.")
            }
            rumlogAutomationGranted = granted
        }
    }

    /// RUMlogNG autostart (opt-in, design doc Offene Punkt 5): when the
    /// toggle is on and RUMlogNG is down, launch it — at most once per
    /// down-period (the flag resets when RUMlogNG comes up), so a failing
    /// launch cannot loop.
    private func autostartCheck() {
        if rumlogRunning {
            autostartLaunched = false
            return
        }
        guard Self.shouldAutostart(enabled: SettingsStore.shared.settings.rumlogAutostart,
                                    running: rumlogRunning,
                                    alreadyLaunched: autostartLaunched) else { return }
        autostartLaunched = true
        launchRumlog()
    }

    /// The autostart decision (pure, testable): launch when the toggle is
    /// on, RUMlogNG is down and we have not launched during this
    /// down-period.
    static func shouldAutostart(enabled: Bool, running: Bool,
                                alreadyLaunched: Bool) -> Bool {
        enabled && !running && !alreadyLaunched
    }

    /// Launches RUMlogNG via NSWorkspace — never via Apple Events (the
    /// Bridge only controls a running RUMlogNG).
    private func launchRumlog() {
        guard let appURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "de.dl2rum.RUMlogNG") else {
            BridgeLog.shared.error("RUMlogNG autostart: app not found for bundle ID de.dl2rum.RUMlogNG.")
            return
        }
        BridgeLog.shared.info("RUMlogNG autostart: launching RUMlogNG.")
        NSWorkspace.shared.openApplication(at: appURL,
                                           configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                BridgeLog.shared.error("RUMlogNG autostart failed: \(error.localizedDescription)")
            }
        }
    }

    func apply(_ engineState: ImportEngine.EngineState) {
        switch engineState {
        case .idle: state = .idle
        case .watching: state = .watching
        case .importing: state = .importing
        case .awaitingPermission: state = .awaitingPermission
        case .waitingForSource: state = .waitingForSource
        case .disabled: state = .disabled
        case .rumlogNotRunning: state = .rumlogNotRunning
        case .error(let msg):
            state = .error
            lastError = msg
        }
    }
}

extension StatusModel.EngineState {
    /// Headline text for the main-window status tabs. The permission hold
    /// reads like the healthy states ("Watching") — the hold itself
    /// surfaces red on the RUMlogNG target (30.12.2026).
    var displayText: String {
        switch self {
        case .idle: return "Idle"
        case .watching: return "Watching"
        case .importing: return "Importing to RUMlogNG"
        case .awaitingPermission: return "Watching"
        case .waitingForSource: return "Waiting for fldigi log"
        case .rumlogNotRunning: return "RUMlogNG not running"
        case .disabled: return "off"
        case .error: return "Error"
        }
    }
}

// MARK: - Menu bar icon signal

/// Menu bar icon signal: the overall state across all channels, in the
/// popover's shared three-color language — red (needs action), green
/// (at least one channel active and healthy), gray (everything off).
/// Record counts (pending/failed) never drive the icon; they live in
/// the channel rows and the main window.
enum MenuBarSignal: Hashable {
    case attention
    case up
    case off

    /// Calibrated colors: darker green / stronger red stay visible on
    /// light and dark menu bars.
    var color: Color {
        switch self {
        case .attention: return Color(red: 0.86, green: 0.05, blue: 0.05)
        case .up: return Color(red: 0.0, green: 0.42, blue: 0.06)
        case .off: return .gray
        }
    }

    var nsColor: NSColor {
        switch self {
        case .attention: return NSColor(calibratedRed: 0.86, green: 0.05, blue: 0.05, alpha: 1)
        case .up: return NSColor(calibratedRed: 0.0, green: 0.42, blue: 0.06, alpha: 1)
        case .off: return NSColor.gray
        }
    }

    /// Overall menu bar icon state: the maximum channel severity across all
    /// health providers — attention (red) wins over healthy (green) wins
    /// over off (gray). The resolver knows no channel: every channel reports
    /// itself via a ChannelHealth provider, and the RUMlogNG target is one
    /// provider among them (attention while it is down). Red conditions:
    /// RUMlogNG down (someone must start it), missing automation permission,
    /// fldigi errors (e.g. missing watch directory), a failed UDP listener
    /// (e.g. port conflict), a QRZ auth hold (no valid key). fldigi waiting
    /// (idle / no source file yet) is healthy — green.
    @MainActor
    static func resolve(healths: [ChannelHealth]) -> MenuBarSignal {
        switch healths.map(\.severity).max() {
        case .attention: return .attention
        case .healthy: return .up
        case .off, .none: return .off
        }
    }

    /// Testable assembly of every channel's health plus the target's.
    /// Main-actor only: reads @MainActor-isolated status model properties.
    @MainActor
    static func currentHealths(status: StatusModel, fanout: FanoutStatusModel,
                               qrzEnabled: Bool, clublogEnabled: Bool,
                               conflict: Bool = false) -> [ChannelHealth] {
        [status.rumlogHealth,
         status.channelHealth,
         fanout.udpHealth(clublogEnabled: clublogEnabled),
         fanout.adifUdpHealth(),
         fanout.qrzHealth(enabled: qrzEnabled, conflict: conflict),
         fanout.clublogHealth(enabled: clublogEnabled, conflict: conflict)]
    }
}

/// Menu-bar popover: per-channel status rows only. Settings, history and
/// import actions live in the main window ("Open Bridge…").
struct MenuBarView: View {
    @EnvironmentObject private var status: StatusModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                let target = status.rumlogHealth
                Circle()
                    .fill(target.severity == .attention ? Color.red : Color.green)
                    .frame(width: 10, height: 10)
                    .help("Import target status (RUMlogNG)")
                Text("PT7MS Bridge")
                    .font(.headline)
                Spacer()
                Text("RUMlog \(target.stateText)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(target.severity == .attention ? Color.red : Color.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill((target.severity == .attention ? Color.red : Color.green).opacity(0.15))
                    )
            }
            Divider()
            ChannelListPane()
            Divider()
            HStack {
                if settings.settings.hotkeyEnabled {
                    Button("Open…", action: openMain)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("b", modifiers: [.control, .option])
                        .help("Global hotkey: ⌃⌥B (toggle in Settings)")
                } else {
                    Button("Open…", action: openMain)
                        .buttonStyle(.borderedProminent)
                        .help("The global hotkey is off (toggle in Settings)")
                }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 300)
        .onAppear { status.refreshTargetStatus() }
    }

    private func openMain() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}

// MARK: - Channel list pane

/// One row per channel (building block in ChannelRow.swift); the fldigi
/// detail lines (last error, permission badge, last import) stay directly
/// under their row.
private struct ChannelListPane: View {
    @EnvironmentObject private var status: StatusModel
    @EnvironmentObject private var fanout: FanoutStatusModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var conflict: QsoUploadUtilityMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if status.rumlogRunning && status.rumlogAutomationGranted == .some(false) {
                // Target warning row: the missing Automation permission
                // blocks every ingest — the whole row opens System Settings.
                // Moved here from under the fldigi row (30.12.2026): the
                // hold belongs to the target, not the receive channel.
                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Automation permission missing — open System Settings", systemImage: "hand.raised.fill")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.12)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            ChannelRow(data: status.channelHealth)
            if let err = status.lastError, status.state != .error {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let at = status.lastImportAt {
                // Compact stamp for the narrow popover row: time-only when
                // the import happened today, the short date otherwise. The
                // prefix names the event — a bare time would be ambiguous.
                Text("last import "
                     + (Calendar.current.isDateInToday(at)
                        ? at.formatted(date: .omitted, time: .shortened)
                        : at.formatted(date: .abbreviated, time: .omitted)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ChannelRow(data: fanout.udpHealth(clublogEnabled: settings.settings.clublogEnabled))
            ChannelRow(data: fanout.adifUdpHealth())
            ChannelRow(data: fanout.qrzHealth(enabled: settings.settings.qrzEnabled,
                                             conflict: conflict.isRunning))
            ChannelRow(data: fanout.clublogHealth(enabled: settings.settings.clublogEnabled,
                                                  conflict: conflict.isRunning))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}
