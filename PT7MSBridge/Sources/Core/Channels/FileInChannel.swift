import Foundation

/// RX channel "file-in" (design doc "ADIF-Rollen"): a pick-and-process
/// channel — the user selects an ADIF file (a RUMlogNG export for Compare,
/// a foreign log for RUMlogNG Ingest), the Bridge reads and parses it and
/// delivers the records with the wire-format label. Not a listener: the
/// channel processes one file per call, driven by the channel page.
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
        case idle, parsing, error(String)
    }

    var onRecords: (([AdifRecord], String) -> Void)?
    /// (state, file name, record count) — the status model applies it.
    var onState: ((State, String?, Int) -> Void)?

    private let parser = AdifFormatParser()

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
    }

    /// Reads and parses one ADIF file; delivers the records with the wire
    /// format label. The file is NOT modified (the user owns it).
    func processFile(at url: URL) {
        onState?(.parsing, url.lastPathComponent, 0)
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let result = parser.parse(text)
            BridgeLog.shared.info("File In: \(url.lastPathComponent): \(result.records.count) record(s) parsed.")
            if !result.records.isEmpty {
                onRecords?(result.records, "ADIF")
            } else {
                BridgeLog.shared.info("File In: no records parsed.")
            }
            if !result.trailingFragment.isEmpty {
                BridgeLog.shared.info("File In: trailing fragment without <EOR> — the file may be truncated.")
            }
            onState?(.idle, url.lastPathComponent, result.records.count)
        } catch {
            BridgeLog.shared.error("File In: read failed: \(error.localizedDescription)")
            onState?(.error("Read failed: \(error.localizedDescription)"), url.lastPathComponent, 0)
        }
    }
}

extension Notification.Name {
    static let fileInProcess = Notification.Name("fileInProcess")
}
