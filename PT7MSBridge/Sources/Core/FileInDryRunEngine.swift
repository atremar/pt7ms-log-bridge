import Foundation

/// File-In dry run (design doc "Upload-Invariante"): compares the parsed
/// file records against the enabled cloud targets WITHOUT uploading and
/// without touching the fan-out store — the report is the product. The
/// fan-out engine supplies the target list (the same opt-in gate the
/// upload path uses); the presence-capable TX channels do the lookup
/// (qrz.com FETCH today, Club Log's query endpoint later).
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
        var entries: [Entry] = []
        /// Batch-level failure (e.g. the API key was rejected).
        var error: String?
    }

    /// (running) — the status model applies it.
    var onRunning: ((Bool) -> Void)?
    /// (done, total) — lookup progress for the status line.
    var onProgress: ((Int, Int) -> Void)?
    /// (report) — the finished run replaces the previous report.
    var onReport: ((Report) -> Void)?

    private let fanoutEngine: FanoutEngine
    private var isRunning = false

    init(fanoutEngine: FanoutEngine) {
        self.fanoutEngine = fanoutEngine
    }

    /// Runs the comparison for one parsed file. A call while a run is in
    /// flight is ignored (the file picker is the only trigger).
    func run(records: [AdifRecord]) {
        guard !isRunning else {
            BridgeLog.shared.info("File In: dry run already running — ignored.")
            return
        }
        let targets = fanoutEngine.presenceTargets(SettingsStore.shared.settings)
        let capable = targets.compactMap { target -> (id: String, name: String, tx: PresenceCheckingTX)? in
            guard let tx = target.tx else { return nil }
            return (target.id, target.name, tx)
        }
        let notChecked = targets.filter { $0.tx == nil }.map { $0.name }
        guard !capable.isEmpty else {
            let message = notChecked.isEmpty
                ? "qrz.com is off — the dry run reads the qrz.com logbook; enable it under TX → qrz.com."
                : "\(notChecked.joined(separator: ", ")) cannot be checked yet, and qrz.com is off — enable qrz.com under TX → qrz.com."
            BridgeLog.shared.info("File In: dry run skipped — \(message)")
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
        var error: String?
        for target in capable {
            let report = await target.tx.checkPresence(records) { [weak self] done, total in
                self?.onProgress?(done, total)
            }
            checked.append(target.name)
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
                            entries: entries, error: error)
        let present = entries.filter { $0.presence == .present }.count
        let missing = entries.filter { $0.presence == .missing }.count
        let unchecked = entries.count - present - missing
        BridgeLog.shared.info(
            "File In: dry run finished — \(present) present, \(missing) missing, " +
            "\(unchecked) not checked" +
            (error.map { "; \($0)" } ?? "") + ".")
        onReport?(report)
    }
}
