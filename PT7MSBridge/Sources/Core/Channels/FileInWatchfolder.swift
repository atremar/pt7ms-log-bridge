import Foundation

/// RX "Folder Watch": the File In channel's inbox watcher (design doc
/// "File-In-Watchfolder", 29.12.2026). Watches a fixed inbox folder — new
/// `.adif` files run through the same flow as a picker selection (parse →
/// role dispatch; in Compare the mandatory check runs read-only and the
/// delta import stays manual at the report; in Ingest the records flow
/// into RUMlogNG). Processed files move to `processed/` — the folder never
/// re-processes, the move is the record (parse failures included: the log
/// carries the outcome, leaving the file in place would retry forever).
///
/// Not a channel of its own: it shares File In's parse, role dispatch,
/// report flow and history — it is the second trigger for the same source
/// (the picker is the first). Opt-in (settings toggle, default off): a
/// silent ingest of dropped files must never surprise.
///
/// Mechanics (the FldigiChannel watch pattern): a DispatchSource on the
/// directory fd fires on changes; a debounce collapses bursts; the
/// stability guard processes a file only when its size is unchanged across
/// one scan pass — a half-copied file would parse as fragments. A
/// follow-up scan picks up files that stabilize without a further folder
/// event.
@MainActor
final class FileInWatchfolder {
    /// The fixed inbox location (design doc decision — not a setting).
    static let inboxPath = "~/Documents/PT7MSbridge/file-in-inbox"
    static var defaultInboxURL: URL {
        URL(fileURLWithPath: (inboxPath as NSString).expandingTildeInPath)
    }

    /// The folder's drop IS the start: the handler parses AND dispatches
    /// (`FileInChannel.processAndStart`).
    var onFile: ((URL) -> Void)?

    private let inboxURL: URL
    private var processedURL: URL {
        inboxURL.appendingPathComponent("processed", isDirectory: true)
    }
    private var source: DispatchSourceFileSystemObject?
    private var debounceTimer: Timer?
    private var followUpTimer: Timer?
    /// Stability guard: last seen size per file name. A file is processed
    /// when a scan finds the same size as the previous scan.
    private var lastSeenSizes: [String: Int] = [:]
    private var armed = false

    init(inboxURL: URL = FileInWatchfolder.defaultInboxURL) {
        self.inboxURL = inboxURL
        observeSettingsChange()
    }

    /// Arms or disarms per the settings toggle (called at launch and on
    /// every settings change — idempotent).
    func refresh() {
        SettingsStore.shared.settings.fileInWatchfolderEnabled ? arm() : disarm()
    }

    func arm() {
        guard !armed else { return }
        do {
            try FileManager.default.createDirectory(at: inboxURL,
                                                    withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: processedURL,
                                                    withIntermediateDirectories: true)
        } catch {
            BridgeLog.shared.error("File In watchfolder: cannot create the inbox: \(error.localizedDescription)")
            return
        }
        let fd = open(inboxURL.path, O_EVTONLY)
        guard fd >= 0 else {
            BridgeLog.shared.error("File In watchfolder: cannot watch the inbox.")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.folderChanged() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
        armed = true
        BridgeLog.shared.info("File In watchfolder: watching \(inboxURL.path).")
        // Startup scan: files already in the inbox get their first sighting
        // here; the follow-up scan processes them once stable.
        scan()
    }

    func disarm() {
        guard armed else { return }
        armed = false
        source?.cancel()
        source = nil
        debounceTimer?.invalidate()
        debounceTimer = nil
        followUpTimer?.invalidate()
        followUpTimer = nil
        lastSeenSizes = [:]
        BridgeLog.shared.info("File In watchfolder: stopped watching the inbox.")
    }

    // MARK: - Scanning

    private func folderChanged() {
        debounceTimer?.invalidate()
        debounceTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.scan() }
        }
    }

    /// One scan pass: discovers `.adif` files, processes the ones whose
    /// size is stable since the previous pass, records the rest for the
    /// next pass.
    func scan() {
        guard armed else { return }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: inboxURL, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var sizes: [String: Int] = [:]
        var ready: [URL] = []
        for url in Self.adifFiles(in: contents) {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            let name = url.lastPathComponent
            if lastSeenSizes[name] == size {
                ready.append(url)
            } else {
                sizes[name] = size
            }
        }
        lastSeenSizes = sizes
        for url in ready {
            process(url)
        }
        if !sizes.isEmpty {
            scheduleFollowUp()
        }
    }

    private func scheduleFollowUp() {
        followUpTimer?.invalidate()
        followUpTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.scan() }
        }
    }

    private func process(_ url: URL) {
        BridgeLog.shared.info("File In watchfolder: processing \(url.lastPathComponent).")
        onFile?(url)
        moveToProcessed(url)
    }

    private func moveToProcessed(_ url: URL) {
        let fm = FileManager.default
        let existing = (try? fm.contentsOfDirectory(at: processedURL,
                                                    includingPropertiesForKeys: nil)) ?? []
        let stamp = Self.processedStamp()
        let target = Self.processedTargetName(for: url, existing: existing, stamp: stamp)
        do {
            try fm.moveItem(at: url, to: processedURL.appendingPathComponent(target))
            BridgeLog.shared.info("File In watchfolder: \(url.lastPathComponent) moved to processed/.")
        } catch {
            BridgeLog.shared.error("File In watchfolder: move to processed/ failed: \(error.localizedDescription)")
        }
    }

    private func observeSettingsChange() {
        NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    // MARK: - Pure helpers (unit-testable)

    /// Discovery: only `.adif` files (case-insensitive), no dotfiles.
    static func adifFiles(in contents: [URL]) -> [URL] {
        contents.filter {
            !$0.lastPathComponent.hasPrefix(".")
                && $0.pathExtension.lowercased() == "adif"
        }
    }

    /// The timestamp prefix for processed/ names.
    static func processedStamp(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// Collision-safe target name in processed/: the timestamp prefix keeps
    /// re-drops of the same file name distinct; a counter resolves repeats
    /// within the same second.
    static func processedTargetName(for url: URL, existing: [URL], stamp: String) -> String {
        let names = Set(existing.map(\.lastPathComponent))
        var target = "\(stamp)-\(url.lastPathComponent)"
        var counter = 1
        while names.contains(target) {
            target = "\(stamp)-\(counter)-\(url.lastPathComponent)"
            counter += 1
        }
        return target
    }
}