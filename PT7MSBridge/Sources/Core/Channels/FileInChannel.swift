import Foundation

/// RX channel "file-in" (design doc "ADIF-Rollen"): a pick-and-process
/// channel — the user selects an ADIF file (a RUMlogNG export for Compare,
/// a foreign log for RUMlogNG Ingest), the Bridge reads and parses it and
/// delivers the records with the wire-format label. Not a listener: the
/// channel processes one file per call, driven by the channel page.
///
/// Two-step flow (design doc "Upload-Invariante", the confirm variant):
/// parsing only DETECTS — the user starts the run explicitly (the channel
/// page shows the count and the start button). Nothing flows before that
/// first click, so picking a file never uploads or imports on its own.
/// The records stay loaded until a new file is picked: a repeated start
/// is safe — the dedupe layers skip what they already know, and the
/// Compare flow re-checks on the same records.
///
/// Roles (the dispatch decides where the records go):
/// - Compare: → FanoutEngine (the shared fanout.json dedupe; the server
///   dedupe reports created/duplicate/updated — the answers are the
///   report). Assumes the file is a RUMlogNG ADIF export.
/// - RUMlogNG Ingest: → the channel's own ingest store → SaveAdif into
///   RUMlogNG (the Rückimport role).
///
/// Cabrillo support is a planned separate parser — the channel is built
/// format-open (the parser is injected at call time).
@MainActor
final class FileInChannel {
    enum State: Equatable {
        case idle, parsing
        /// The file is parsed; the records wait for the user's first start.
        case detected(Int)
        case error(String)
    }

    var onRecords: (([AdifRecord], String) -> Void)?
    /// (state, file name, record count) — the status model applies it.
    var onState: ((State, String?, Int) -> Void)?

    private let parser = AdifFormatParser()
    /// The loaded records (the last parsed file with records) — they stay
    /// available for re-runs until a new file is picked or a parse fails.
    private var loaded: (records: [AdifRecord], fileName: String)?

    init() {
        observeProcessRequest()
    }

    /// The channel page posts the picked file URL — self-contained, the
    /// owner only drives the lifecycle.
    private func observeProcessRequest() {
        NotificationCenter.default.addObserver(
            forName: .fileInProcess, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let url = notification.object as? URL else { return }
            processFile(at: url)
        }
        NotificationCenter.default.addObserver(
            forName: .fileInStart, object: nil, queue: .main
        ) { [weak self] _ in
            self?.startLoaded()
        }
    }

    /// Reads and parses one ADIF file; the detected records WAIT for the
    /// user's first start (nothing is dispatched here). The file is NOT
    /// modified (the user owns it).
    func processFile(at url: URL) {
        onState?(.parsing, url.lastPathComponent, 0)
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let result = parser.parse(text)
            BridgeLog.shared.info("File In: \(url.lastPathComponent): \(result.records.count) record(s) parsed\(result.skippedSuffix).")
            if !result.records.isEmpty {
                loaded = (result.records, url.lastPathComponent)
                onState?(.detected(result.records.count), url.lastPathComponent,
                         result.records.count)
            } else if result.malformedSkipped > 0 {
                loaded = nil
                // Every record was rejected — suspicious for a picked file;
                // the UI stays .idle, the log carries the detail.
                BridgeLog.shared.error("File In: no records parsed\(result.skippedSuffix).")
                onState?(.idle, url.lastPathComponent, 0)
            } else {
                loaded = nil
                BridgeLog.shared.info("File In: no records parsed.")
                onState?(.idle, url.lastPathComponent, 0)
            }
            if !result.trailingFragment.isEmpty {
                BridgeLog.shared.info("File In: trailing fragment without <EOR> — the file may be truncated.")
            }
        } catch {
            loaded = nil
            BridgeLog.shared.error("File In: read failed: \(error.localizedDescription)")
            onState?(.error("Read failed: \(error.localizedDescription)"), url.lastPathComponent, 0)
        }
    }

    /// The user's start (the channel page's button): dispatches the loaded
    /// records through the role dispatch. The records stay loaded for
    /// re-runs — a policy switch re-runs without re-picking the file, and
    /// a repeated start is safe (the dedupe layers skip what they know).
    /// No-op without loaded records.
    func startLoaded() {
        guard let loaded else { return }
        onRecords?(loaded.records, "ADIF")
        onState?(.idle, loaded.fileName, loaded.records.count)
    }

    /// The watchfolder flow (design doc "File-In-Watchfolder"): the
    /// folder's drop IS the user's start — parse and dispatch in one step.
    /// In Compare the mandatory check runs read-only (the delta import
    /// stays manual at the report); in Ingest the records flow into
    /// RUMlogNG. A parse with no records is a no-op here (nothing loaded).
    func processAndStart(at url: URL) {
        processFile(at: url)
        startLoaded()
    }
}

extension Notification.Name {
    static let fileInProcess = Notification.Name("fileInProcess")
    static let fileInStart = Notification.Name("fileInStart")
    /// The confirm dialog's "Import" button: the delta import starts for
    /// the dry run's missing QSOs (the engine holds records + report).
    static let fileInImportDelta = Notification.Name("fileInImportDelta")
}
