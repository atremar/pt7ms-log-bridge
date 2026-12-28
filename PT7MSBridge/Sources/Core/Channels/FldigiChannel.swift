import Foundation

/// RX channel "fldigi": watches fldigi's ADIF handoff file
/// (`~/.fldigi/temp/log.adif`), debounces writer activity, parses with
/// `AdifFormatParser` and delivers complete record batches.
///
/// Owns everything file-related: watcher arming/recovery, the quiet
/// handling of an absent source file, and the post-import "empty source"
/// action (guarded by content identity with the read text + fragment
/// state; the hub triggers it after a fully successful ingest). fldigi's
/// temp file is its handoff export for external programs — the logbook
/// (logbook.adif) is untouched.
@MainActor
final class FldigiChannel: RXChannel {
    let id = "fldigi"

    var onRecords: (([AdifRecord]) -> Void)?
    var onState: ((ChannelState) -> Void)?

    private let parser: QSOFormatParser = AdifFormatParser()
    private var watcher: DispatchSourceFileSystemObject?
    private var debounceTimer: Timer?
    private var rearmTimer: Timer?
    private var isRunning = false
    private var path: URL
    /// Monotonic poll counter: async read passes initiated before a newer
    /// poll are dropped at delivery, so `lastRead` always matches the newest
    /// initiated poll (path change, debounce overlap).
    private var pollGeneration = 0
    /// State of the most recent source read; guards the post-import source
    /// empty (content identical to the imported text, no incomplete tail
    /// record — C-10 content identity instead of an mtime race).
    private var lastRead: SourceRead?
    /// One hint per persistent fragment: fldigi streams records, so a tail
    /// fragment during a write burst is normal. The line fires once and only
    /// re-arms after the fragment resolved — no per-poll log spam.
    private var fragmentWasLogged = false

    private struct SourceRead {
        let text: String
        let fragmentEmpty: Bool
    }

    init(path: URL? = nil) {
        // Explicit injection wins (tests); otherwise the configured channel path.
        self.path = path ?? SettingsStore.shared.settings.fldigiLogURL
    }

    func start() {
        isRunning = true
        BridgeLog.shared.info("fldigi channel watching \(path.path)")
        armWatcher()
        pollNow()
    }

    func stop() {
        isRunning = false
        watcher?.cancel()
        watcher = nil
        debounceTimer?.invalidate()
        debounceTimer = nil
        rearmTimer?.invalidate()
        rearmTimer = nil
    }

    /// Applies a new source path; re-arms the watcher when running and the
    /// path actually changed.
    func update(path newURL: URL) {
        guard newURL != path else { return }
        path = newURL
        guard isRunning else { return }
        watcher?.cancel()
        watcher = nil
        armWatcher()
        pollNow()
    }

    /// One read+parse+deliver pass (start-up catch-up, manual retry) without
    /// touching the watcher. The file read runs off the main actor; parsing
    /// and delivery resume after it returns, in initiation order.
    func pollNow() {
        pollGeneration += 1
        let generation = pollGeneration
        let fileURL = path
        Task { [weak self] in
            let outcome = await Self.readSource(fileURL)
            guard let self, self.isRunning, generation == self.pollGeneration else { return }
            switch outcome {
            case .absent:
                // Missing file is expected before fldigi's first QSO; the
                // watch-target state already covers it — stay quiet to
                // avoid log spam.
                return
            case .unreadable:
                BridgeLog.shared.error("Cannot read log file: \(self.path)")
            case .present(let text):
                let result = self.parser.parse(text)
                self.lastRead = SourceRead(text: text, fragmentEmpty: result.trailingFragment.isEmpty)
                if !result.records.isEmpty {
                    BridgeLog.shared.info("fldigi log: \(result.records.count) record(s) parsed\(result.skippedSuffix).")
                } else if result.malformedSkipped > 0 {
                    // The parser's raw-content skip lines carry no channel
                    // context — this line is the attribution for a fully
                    // failed read.
                    BridgeLog.shared.error("fldigi log: no record(s) parsed\(result.skippedSuffix).")
                } else {
                    BridgeLog.shared.info("fldigi log: no records parsed.")
                }
                self.logFragmentIfNeeded(result.trailingFragment)
                self.onRecords?(result.records)
            }
        }
    }

    /// Fragment observation (see fragmentWasLogged): fires once per
    /// unresolved fragment, not per poll.
    private func logFragmentIfNeeded(_ fragment: String) {
        if fragment.isEmpty {
            fragmentWasLogged = false
        } else if !fragmentWasLogged {
            BridgeLog.shared.info("fldigi log: trailing fragment without <EOR>: \(String(fragment.prefix(120)))")
            fragmentWasLogged = true
        }
    }

    /// Reads the source file off the main actor. `nonisolated` async
    /// functions run on the global concurrent executor, not on the caller's
    /// actor, so the disk I/O never blocks the menu bar UI.
    private nonisolated static func readSource(_ fileURL: URL) async -> SourceOutcome {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .absent }
        guard let text = try? String(contentsOfFile: fileURL.path, encoding: .utf8) else {
            return .unreadable
        }
        return .present(text: text)
    }

    // MARK: - Watching

    @discardableResult
    private func armWatcher() -> Bool {
        let fd = open(path.path, O_EVTONLY)
        guard fd >= 0 else {
            if FileManager.default.fileExists(atPath: path.deletingLastPathComponent().path) {
                // Directory exists, file doesn't: with clear-source-after-import
                // the file is empty-but-present; absent means fldigi has not
                // logged its first QSO yet (or was reset) — a normal waiting
                // state, not an error. The re-arm retry re-arms the watcher
                // and catches up with a read as soon as fldigi recreates the
                // file — the creation content would otherwise sit unread
                // until the next write event.
                BridgeLog.shared.info("Watch target not present yet: \(path.path)")
                onState?(.waiting)
            } else {
                BridgeLog.shared.error("Cannot open watch target: \(path.path)")
                onState?(.failed("Cannot open watch target: \(path.path)"))
            }
            scheduleRearmRetry()
            return false
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main
        )
        source.setEventHandler { [weak self] in self?.schedulePoll() }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
        return true
    }

    /// fldigi may not have created log.adif yet (first QSO pending) — retry
    /// opening the watch target instead of staying dead until a settings edit.
    private func scheduleRearmRetry() {
        rearmTimer?.invalidate()
        rearmTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.recoverWatcher() }
        }
    }

    /// The re-arm step (the 10-s retry while the source file is absent):
    /// re-arms the watcher and catches up with a read — the file may
    /// already carry fldigi's first QSO(s); the creation happened while no
    /// watcher was armed, so no write event will fire for it. Internal for
    /// unit tests.
    func recoverWatcher() {
        guard isRunning else { return }
        if armWatcher() {
            BridgeLog.shared.info("Watch target recovered: \(path.path)")
            onState?(.up)
            pollNow()
        }
    }

    private func schedulePoll() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.debounceTimer?.invalidate()
            let timer = Timer(timeInterval: 1.0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.pollAndReArm() }
            }
            self.debounceTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func pollAndReArm() {
        pollNow()
        armWatcher()  // fldigi may truncate/replace the file
    }

    // MARK: - Source maintenance

    /// Empties the source file after a fully successful ingest (hub calls
    /// this). Guards: setting on, read state known, the file still carries
    /// exactly the text that was read and parsed (content identity — an
    /// mtime check cannot prove that: C-10), and no incomplete tail record —
    /// otherwise the next poll handles the new content. Never on failure:
    /// records must stay re-offerable from the source. A microsecond window
    /// remains between this read and the remove (documented in the design
    /// doc); a record lost there is recoverable from fldigi's
    /// logbook.adif. The file is removed and immediately recreated empty
    /// (not truncated in place): a fresh inode rules out sparse NUL holes
    /// from a writer holding a non-append file descriptor, and the watcher
    /// re-arms via the .delete event so the status stays "watching" instead
    /// of dropping to waiting. fldigi appends its next record to the empty
    /// file.
    func clearSourceIfSafe() async {
        guard SettingsStore.shared.settings.clearSourceAfterImport else { return }
        guard let read = lastRead else { return }
        let current = await Self.readSource(path)
        guard case .present(let text) = current,
              Self.isSafeToEmpty(readText: read.text,
                                 fragmentEmpty: read.fragmentEmpty,
                                 currentText: text) else {
            BridgeLog.shared.info("Source not emptied: file changed or incomplete tail record.")
            return
        }
        do {
            try FileManager.default.removeItem(at: path)
            if !FileManager.default.fileExists(atPath: path.path)
                && !FileManager.default.createFile(atPath: path.path, contents: nil) {
                BridgeLog.shared.error("Source emptied, but empty source file could not be recreated: \(path.path)")
            }
            BridgeLog.shared.info("Source log emptied: \(path.path)")
        } catch {
            BridgeLog.shared.error("Failed to empty source log: \(error.localizedDescription)")
        }
    }

    /// Content-identity guard (C-10): the source may only be emptied when
    /// it still carries exactly the text that was parsed and imported; any
    /// writer activity after that read shows up as changed text. Internal
    /// for unit tests.
    static func isSafeToEmpty(readText: String, fragmentEmpty: Bool, currentText: String) -> Bool {
        currentText == readText && fragmentEmpty
    }
}

/// Outcome of one off-main source read (file-level type keeps it
/// nonisolated/Sendable outside the @MainActor class).
private enum SourceOutcome {
    /// File does not exist — normal state before fldigi's first QSO.
    case absent
    /// File exists but could not be read.
    case unreadable
    /// Text read; `clearSourceIfSafe` re-reads the file and compares it
    /// against this text before emptying (C-10 content identity).
    case present(text: String)
}
