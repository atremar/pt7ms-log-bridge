import SwiftUI

/// Observable fan-out status for the main window (N1MM UDP channel page).
/// Mirrors the StatusModel pattern; feeds the menu bar icon's overall
/// state (listener state + per-target auth halts). Internally generic
/// over the engine's target registry (counts and auth halts keyed by
/// target ID); the qrz/clublog accessors keep the channel-specific UI
/// providers stable.
@MainActor
final class FanoutStatusModel: ObservableObject {
    static let shared = FanoutStatusModel()

    enum ListenerState: String {
        case disabled = "Listener disabled"
        case listening = "Listening for broadcasts"
        case failed = "Listener error"
    }

    @Published var state: ListenerState = .disabled
    @Published var lastError: String?
    /// Auth halt per target ID ("qrz", "clublog"); a settings change
    /// clears it (the user may have fixed the credentials). Drives the
    /// menu bar icon's red state while the target is enabled.
    @Published private(set) var authHalts: [String: Bool] = [:]
    /// Upload counters per target ID.
    @Published private(set) var targetCounts: [String: FanoutEngine.TargetCounts] = [:]
    @Published var receivedCount: Int = 0
    /// Fan-out history tail snapshot from the store (engines emit only the
    /// newest entries; the received count still spans the full history).
    @Published var entries: [FanoutEntry] = []
    @Published var lastReceivedAt: Date?

    // MARK: - ADIF UDP observation channel (design doc "UDP ADIF")

    @Published var adifUdpState: UdpBroadcastChannel.State = .disabled
    @Published var adifUdpReceivedCount = 0
    @Published var adifUdpLastReceivedAt: Date?

    func applyAdifUdp(_ state: UdpBroadcastChannel.State) {
        adifUdpState = state
    }

    func adifUdpDatagramReceived() {
        adifUdpReceivedCount += 1
        adifUdpLastReceivedAt = Date()
    }

    // MARK: - UDP In ingest pipeline (role Ingest)

    @Published var adifUdpIngestState: UdpIngestEngine.State = .idle
    @Published var adifUdpIngestPending = 0
    @Published var adifUdpIngestImported = 0
    @Published var adifUdpIngestFailed = 0
    @Published var adifUdpIngestEntries: [ImportEntry] = []

    func applyAdifUdpIngest(_ state: UdpIngestEngine.State) {
        adifUdpIngestState = state
    }

    func applyAdifUdpIngestCounts(pending: Int, imported: Int, failed: Int,
                                  entries: [ImportEntry]) {
        adifUdpIngestPending = pending
        adifUdpIngestImported = imported
        adifUdpIngestFailed = failed
        adifUdpIngestEntries = entries
    }

    // MARK: - UDP In observe history (26.12.2026)

    /// The Observe mode's surface: one row per received datagram (time,
    /// size, sniffed format, content hint). In-memory, newest first,
    /// tail-capped — the raw archive holds the full datagrams.
    @Published var adifUdpObserveEntries: [UdpDatagramInfo] = []

    func applyAdifUdpDatagram(_ info: UdpDatagramInfo) {
        adifUdpObserveEntries.insert(info, at: 0)
        if adifUdpObserveEntries.count > 50 {
            adifUdpObserveEntries.removeLast(adifUdpObserveEntries.count - 50)
        }
    }

    /// The Observe history's "Reset all…": clears the in-memory datagram
    /// list — the bridge log and the raw archive keep everything.
    func clearAdifUdpObserveEntries() {
        adifUdpObserveEntries = []
    }

    // MARK: - Fan-out actions (wired by the app entry to the engine)

    /// The enable-confirmation's count provider (the Settings dialogs ask
    /// before the backfill runs) — synchronous, hence a closure.
    var backfillCountProvider: ((String) -> Int)?

    func pendingBackfillCount(for tx: String) -> Int {
        backfillCountProvider?(tx) ?? 0
    }

    // MARK: - File In channel (role dispatch)

    @Published var fileInState: FileInChannel.State = .idle
    @Published var fileInFileName: String?
    @Published var fileInRecordCount = 0
    @Published var fileInIngestState: UdpIngestEngine.State = .idle
    @Published var fileInIngestPending = 0
    @Published var fileInIngestImported = 0
    @Published var fileInIngestFailed = 0
    @Published var fileInIngestEntries: [ImportEntry] = []

    func applyFileIn(_ state: FileInChannel.State, fileName: String?, recordCount: Int) {
        fileInState = state
        if let fileName { fileInFileName = fileName }
        fileInRecordCount = recordCount
    }

    func applyFileInIngest(_ state: UdpIngestEngine.State) {
        fileInIngestState = state
    }

    func applyFileInIngestCounts(pending: Int, imported: Int, failed: Int,
                                 entries: [ImportEntry]) {
        fileInIngestPending = pending
        fileInIngestImported = imported
        fileInIngestFailed = failed
        fileInIngestEntries = entries
    }

    // MARK: - File In dry run (Compare mode)

    @Published var fileInDryRunRunning = false
    @Published var fileInDryRunDone = 0
    @Published var fileInDryRunTotal = 0
    @Published var fileInDryRunReport: FileInDryRunEngine.Report?
    /// The Compare report's import offer: true once the delta import ran
    /// for the current report — the Import button hides afterwards. A new
    /// check (new report) or Clear report… re-arms it.
    @Published var fileInDeltaImportDone = false

    func applyDryRunRunning(_ running: Bool) {
        fileInDryRunRunning = running
        if running {
            fileInDryRunDone = 0
            fileInDryRunTotal = 0
        }
    }

    func applyDryRunProgress(done: Int, total: Int) {
        fileInDryRunDone = done
        fileInDryRunTotal = total
    }

    func applyDryRunReport(_ report: FileInDryRunEngine.Report) {
        fileInDryRunReport = report
        fileInDeltaImportDone = false
    }

    /// The Compare mode's "Clear report…": drops the in-memory dry-run
    /// report. The shared fan-out store is NOT touched — its reset lives
    /// on the Routing page.
    func clearDryRunReport() {
        fileInDryRunReport = nil
        fileInDeltaImportDone = false
    }

    /// Health provider for the ADIF UDP observation channel (mirrors
    /// `udpHealth`): off when disabled, healthy "receiving" while the
    /// listener is up, attention with the failure detail.
    func adifUdpHealth() -> ChannelHealth {
        switch adifUdpState {
        case .disabled:
            return .off(.adifUdpRX)
        case .listening:
            return .healthy(.adifUdpRX, stateText: "receiving")
        case .failed(let message):
            return ChannelHealth(id: .adifUdpRX, severity: .attention,
                                 stateText: "error", detailText: message,
                                 statsText: nil, statsFailedText: nil)
        }
    }

    /// Health provider for the File In channel (routing page node). A
    /// pick-and-process channel has no "off" toggle: gray until a file
    /// is loaded ("aktiv wenn Datei geladen"), green with the record
    /// count, red with the parse error. With the watchfolder on, the
    /// empty state is green "watching" — the inbox is an active listener
    /// then. The logbook check runs green ("checking…") — its outcome
    /// lives on the channel page.
    func fileInHealth(watchfolderEnabled: Bool = false) -> ChannelHealth {
        if fileInDryRunRunning {
            return .healthy(.fileRX, stateText: "checking…")
        }
        switch fileInState {
        case .error(let message):
            return ChannelHealth(id: .fileRX, severity: .attention,
                                 stateText: "error", detailText: message,
                                 statsText: nil, statsFailedText: nil)
        case .parsing:
            return .healthy(.fileRX, stateText: "parsing")
        case .idle:
            guard fileInRecordCount > 0 else {
                if watchfolderEnabled {
                    return .healthy(.fileRX, stateText: "watching")
                }
                return ChannelHealth(id: .fileRX, severity: .off, stateText: "no file",
                                     detailText: nil, statsText: nil, statsFailedText: nil)
            }
            return .healthy(.fileRX, stateText: "\(fileInRecordCount) QSOs")
        case .detected(let count):
            return .healthy(.fileRX, stateText: "\(count) QSOs")
        }
    }

    // MARK: - Per-target accessors (UI providers stay channel-specific)

    var qrzAuthHalted: Bool { authHalts["qrz"] ?? false }
    var clublogAuthHalted: Bool { authHalts["clublog"] ?? false }

    var pendingCount: Int { targetCounts["qrz"]?.pending ?? 0 }
    var uploadedCount: Int { targetCounts["qrz"]?.uploaded ?? 0 }
    var failedCount: Int { targetCounts["qrz"]?.failed ?? 0 }
    var deletedCount: Int { targetCounts["qrz"]?.deleted ?? 0 }

    var clublogPendingCount: Int { targetCounts["clublog"]?.pending ?? 0 }
    var clublogUploadedCount: Int { targetCounts["clublog"]?.uploaded ?? 0 }
    var clublogFailedCount: Int { targetCounts["clublog"]?.failed ?? 0 }

    /// Status dot: green (listener bound), gray (disabled), red (failed)
    /// — the shared three-color channel language.
    var statusDotColor: Color {
        switch state {
        case .listening: return .green
        case .disabled: return .gray
        case .failed: return .red
        }
    }

    func apply(_ engineState: FanoutEngine.FanoutState) {
        switch engineState {
        case .disabled:
            state = .disabled
        case .listening:
            state = .listening
        case .failed(let message):
            state = .failed
            lastError = message
        }
    }

    /// Auth-halt updates from the engine's target registry.
    func setAuthHalted(_ targetID: String, _ halted: Bool) {
        authHalts[targetID] = halted
    }

    func updateCounts(received: Int, counts: [String: FanoutEngine.TargetCounts],
                      entries: [FanoutEntry]) {
        receivedCount = received
        targetCounts = counts
        self.entries = entries
        // Entries append in arrival order: the tail's last element is the
        // most recent — O(1) instead of a max scan over every record
        // (review C-15).
        lastReceivedAt = entries.last?.receivedAt
    }
}
