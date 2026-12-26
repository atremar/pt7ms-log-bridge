import Foundation

/// File-In dry run (design doc "Upload-Invariante"): compares the parsed
/// file records against the selected cloud logbooks WITHOUT uploading
/// and without touching the fan-out store — the report is the product.
/// The fan-out engine supplies the target list (the same opt-in gate the
/// upload path uses, narrowed by the File-In logbook selection); the
/// presence-capable TX channels do the lookup (qrz.com FETCH today,
/// Club Log's query endpoint later). The run is mandatory: the delta
/// import only follows after the user confirms it — the engine retains
/// the last run (records + report) as the confirm step's input.
@MainActor
final class FileInDryRunEngine {

    /// One record's outcome at one target.
    struct Entry: Equatable {
        let record: AdifRecord
        let targetID: String
        let presence: Presence
    }

    /// The dry-run report the channel page shows until the next run.
    struct Report: Equatable {
        var checkedTargets: [String] = []
        /// Enabled targets without the presence-check capability —
        /// reported as "not checked" instead of silently skipped.
        var notCheckedTargets: [String] = []
        /// Target ID → display name ("qrz" → "QRZ") — the confirm
        /// dialog and the history header name the logbooks.
        var targetNames: [String: String] = [:]
        var entries: [Entry] = []
        /// Batch-level failure (e.g. the API key was rejected).
        var error: String?

        /// The QSOs missing in at least one checked logbook — the delta
        /// the confirmed import sends.
        var missingKeys: Set<String> {
            Set(entries.filter { $0.presence == .missing }
                .map { $0.record.dedupeKey })
        }
    }

    /// The finished run: the records plus their report — exactly what
    /// the confirmed delta import needs.
    struct LastRun {
        let records: [AdifRecord]
        let report: Report
    }

    /// (running) — the status model applies it.
    var onRunning: ((Bool) -> Void)?
    /// (done, total) — lookup progress for the status line.
    var onProgress: ((Int, Int) -> Void)?
    /// (report) — the finished run replaces the previous report.
    var onReport: ((Report) -> Void)?

    /// The last finished run — the confirm step's input; replaced by
    /// every finished run.
    private(set) var lastRun: LastRun?

    private let fanoutEngine: FanoutEngine
    private var isRunning = false

    init(fanoutEngine: FanoutEngine) {
        self.fanoutEngine = fanoutEngine
    }

    /// Runs the comparison for one parsed file. A call while a run is in
    /// flight is ignored (the start button is the only trigger).
    func run(records: [AdifRecord]) {
        guard !isRunning else {
            BridgeLog.shared.info("File In: logbook check already running — ignored.")
            return
        }
        let settings = SettingsStore.shared.settings
        let enabled = fanoutEngine.presenceTargets(settings)
        let selected = enabled.filter { settings.fileInCompareTargets.contains($0.id) }
        let capable = selected.compactMap { target -> (id: String, name: String, tx: PresenceCheckingTX)? in
            guard let tx = target.tx else { return nil }
            return (target.id, target.name, tx)
        }
        let notChecked = selected.filter { $0.tx == nil }.map { $0.name }
        guard !capable.isEmpty else {
            let message: String
            if enabled.isEmpty {
                message = "qrz.com is off — the check reads the qrz.com logbook; switch it on under TX → qrz.com."
            } else if selected.isEmpty {
                message = "No logbook selected for the check — pick at least one logbook below."
            } else {
                message = "\(notChecked.joined(separator: ", ")) cannot be checked yet — no logbook query available."
            }
            BridgeLog.shared.info("File In: check skipped — \(message)")
            onReport?(Report(notCheckedTargets: notChecked, error: message))
            return
        }
        isRunning = true
        onRunning?(true)
        Task { [weak self] in
            await self?.performRun(records: records, capable: capable,
                                   notChecked: notChecked)
        }
    }

    private func performRun(records: [AdifRecord],
                            capable: [(id: String, name: String, tx: PresenceCheckingTX)],
                            notChecked: [String]) async {
        var entries: [Entry] = []
        var checked: [String] = []
        var targetNames: [String: String] = [:]
        var error: String?
        for target in capable {
            let report = await target.tx.checkPresence(records) { [weak self] done, total in
                self?.onProgress?(done, total)
            }
            checked.append(target.name)
            targetNames[target.id] = target.name
            entries += report.results.map {
                Entry(record: $0.record, targetID: target.id, presence: $0.presence)
            }
            if error == nil, let targetError = report.error {
                error = "\(target.name): \(targetError)"
            }
        }
        isRunning = false
        onRunning?(false)
        let report = Report(checkedTargets: checked, notCheckedTargets: notChecked,
                            targetNames: targetNames, entries: entries, error: error)
        let present = entries.filter { $0.presence == .present }.count
        let missing = entries.filter { $0.presence == .missing }.count
        let unchecked = entries.count - present - missing
        BridgeLog.shared.info(
            "File In: logbook check finished — \(present) already in the logbook, " +
            "\(missing) missing, \(unchecked) could not be checked" +
            (error.map { "; \($0)" } ?? "") + ".")
        lastRun = LastRun(records: records, report: report)
        onReport?(report)
    }
}
