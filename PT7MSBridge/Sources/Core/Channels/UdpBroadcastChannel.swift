import Foundation

/// Universal UDP broadcast listener (design doc "UDP ADIF", decision
/// 24.12.2026): one transport that sniffs and parses ALL broadcast formats —
/// N1MM `<contactinfo>`/`<contactdelete>`/`<contactreplace>` XML, the
/// `QsoLoggedInfoAdif` XML envelope (RUMlogNG's ADIF broadcast wraps
/// HTML-escaped ADIF, fields space-separated, lowercase `<eor>`, FREQ in
/// MHz) and raw ADIF (WSJT-X style). RUMlogNG's format selector (N1MM /
/// ADIF / BEIDES) decides what arrives on the port, and BEIDES mixes both
/// formats into the same target (observed live 24.12.2026) — so the
/// listener must cope with everything.
///
/// Observation phase: the instance on the ADIF port (2333) logs every
/// datagram — raw text plus the parsed fields — to the bridge log and is
/// deliberately NOT wired into the fan-out hub yet (no dedupe, no store,
/// no offers). The proven N1MM listener (`UdpContactInfoChannel`, port
/// 12060) stays untouched; switching it to this universal class is the
/// deliberate Phase-2 step, gated on the cross-format dedupe-equivalence
/// tests (same QSO via contactinfo and envelope must yield the same
/// `dedupeKey` — verified for the captured pair).
///
/// The transport skeleton mirrors `UdpContactInfoChannel` (connection cap,
/// size cap, idle sweep, coalesced anomaly summaries, opt-in raw archive
/// before parse). Known temporary duplication: consolidating both UDP
/// listeners into the shared base is the Phase-2 refactor.
///
/// Edit/delete semantics exist only in the N1MM XML path — the envelope
/// and raw-ADIF shapes carry no delete protocol.
@preconcurrency import Network

@MainActor
final class UdpBroadcastChannel {
    let id = "udp-broadcast"

    enum State: Equatable {
        case disabled, listening, failed(String)
    }

    /// Listener state for the status model (mirrors FanoutEngine.FanoutState).
    var onStateChange: ((State) -> Void)?
    /// Fired once per ingested datagram (drives received/last-received UI).
    var onDatagram: (() -> Void)?
    /// Hub wire-in for the later routing decision — nil during observation.
    var onRecords: (([AdifRecord]) -> Void)?
    /// N1MM deletion broadcasts (only the contactinfo XML path produces them).
    var onDeletions: (([ContactDeletion]) -> Void)?
    /// N1MM edit replacements (only the contactinfo XML path produces them).
    var onReplacements: (([AdifRecord]) -> Void)?

    private let adifParser = AdifFormatParser()
    private let n1mmParser = N1MMContactInfoParser()
    private var listener: NWListener?
    /// Open datagram connections, cancelled on stop (keyed by object identity).
    /// `sequence` preserves accept order for FIFO eviction, `lastActivity`
    /// feeds the idle sweep.
    private struct TrackedConnection {
        let connection: NWConnection
        let sequence: Int
        var lastActivity: Date
    }
    private var connections: [ObjectIdentifier: TrackedConnection] = [:]
    private var nextConnectionSequence = 0
    private var housekeepingTimer: Timer?
    /// Coalesced abnormal-traffic counters: one summary log per window instead
    /// of one line per event — a flooder must not be able to flood the bridge
    /// log. Parse-diagnostics lines are deliberately NOT coalesced; they are
    /// the per-datagram observation.
    private struct AnomalyStats {
        var oversizeDatagrams = 0
        var invalidUTF8Datagrams = 0
        var evictedConnections = 0
    }
    private var anomalies = AnomalyStats()
    private var anomalyWindowStart: Date?
    private var isRunning = false
    private var isListening = false
    private var port: UInt16

    /// Resource-DoS guards (same values as the N1MM channel).
    private static let maxConnections = 64
    private static let maxDatagramBytes = 16 * 1024
    private static let housekeepingInterval: TimeInterval = 60
    private static let idleConnectionTimeout: TimeInterval = 5 * 60
    private static let anomalyLogWindow: TimeInterval = 60

    init(port: UInt16? = nil) {
        if let port {
            self.port = port
        } else {
            self.port = Self.validatedPort(SettingsStore.shared.settings.adifUdpPort)
        }
        observeSettingsChange()
    }

    func start() {
        isRunning = true
        startHousekeeping()
        applySettings()
    }

    func stop() {
        isRunning = false
        housekeepingTimer?.invalidate()
        housekeepingTimer = nil
        listener?.cancel()
        listener = nil
        isListening = false
        for tracked in connections.values {
            // Break the stateUpdateHandler → connection retain cycle.
            tracked.connection.stateUpdateHandler = nil
            tracked.connection.cancel()
        }
        connections.removeAll()
        // Flush pending anomaly counters so a shutdown cannot swallow them.
        flushAnomalies(force: true)
    }

    /// Applies a new port; restarts the listener when running and changed.
    func update(port newPort: UInt16) {
        guard newPort != port else { return }
        port = newPort
        guard isRunning else { return }
        listener?.cancel()
        listener = nil
        isListening = false
        startListener()
    }

    // MARK: - Settings

    /// Reacts to settings changes: enables/disables the listener, applies a
    /// changed port. Self-contained — the observation channel is not owned
    /// by an engine that would do this for it.
    private func observeSettingsChange() {
        NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applySettings() }
        }
    }

    private func applySettings() {
        guard isRunning else { return }
        let settings = SettingsStore.shared.settings
        guard settings.adifUdpEnabled else {
            if listener != nil || isListening {
                listener?.cancel()
                listener = nil
                isListening = false
            }
            onStateChange?(.disabled)
            return
        }
        let newPort = Self.validatedPort(settings.adifUdpPort)
        if newPort != port {
            port = newPort
            listener?.cancel()
            listener = nil
            isListening = false
        }
        // Idempotent: repeated applySettings() calls must not stack a second
        // listener on the same port (guard on the listener object, not on the
        // ready state — during `.preparing`/`.waiting` isListening is false).
        guard listener == nil else { return }
        startListener()
    }

    private static func validatedPort(_ configured: Int) -> UInt16 {
        (1...65535).contains(configured)
            ? UInt16(configured)
            : UInt16(AppSettings.default.adifUdpPort)
    }

    // MARK: - Listener

    private func startListener() {
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            let message = "Invalid UDP port: \(port)"
            BridgeLog.shared.error(message)
            onStateChange?(.failed(message))
            return
        }
        guard let listener = try? NWListener(using: parameters, on: endpointPort) else {
            let message = "Cannot create UDP listener on port \(port)"
            BridgeLog.shared.error(message)
            onStateChange?(.failed(message))
            return
        }
        // Defensive: never leak an existing listener on reassignment
        // (regular paths cancel and nil it first).
        self.listener?.cancel()
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.handleListenerState(state) }
        }
        listener.start(queue: DispatchQueue(label: "pt7ms.adifudp.listener"))
        BridgeLog.shared.info("UDP In listener starting on port \(port).")
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            isListening = true
            BridgeLog.shared.info("UDP In listener bound to port \(port).")
            onStateChange?(.listening)
        case .failed(let error):
            isListening = false
            let message = "UDP In listener failed on port \(port): \(error)"
            BridgeLog.shared.error(message)
            onStateChange?(.failed(message))
        case .cancelled:
            isListening = false
        case .waiting(let error):
            // Typically EADDRINUSE — surface as failure, another process owns
            // the port (or an old app instance is still running).
            let message = "UDP In listener waiting on port \(port): \(error)"
            BridgeLog.shared.error(message)
            onStateChange?(.failed(message))
        default:
            break
        }
    }

    // MARK: - Datagrams

    private func accept(_ connection: NWConnection) {
        // Cap guard: when the map is full, evict the oldest — never reject
        // the new connection, so a flooder cycling remote ports cannot starve
        // legitimate senders out.
        if connections.count >= Self.maxConnections {
            evictOldestConnection()
        }
        connections[ObjectIdentifier(connection)] = TrackedConnection(
            connection: connection,
            sequence: nextConnectionSequence,
            lastActivity: Date()
        )
        nextConnectionSequence += 1
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.handleConnectionState(state, connection: connection) }
        }
        connection.start(queue: DispatchQueue(label: "pt7ms.adifudp.receive"))
    }

    private func evictOldestConnection() {
        guard let oldest = connections.values.min(by: { $0.sequence < $1.sequence }) else { return }
        recordAnomaly { $0.evictedConnections += 1 }
        drop(oldest.connection)
    }

    private func handleConnectionState(_ state: NWConnection.State, connection: NWConnection) {
        switch state {
        case .ready:
            receive(on: connection)
        case .failed, .cancelled:
            drop(connection)
        default:
            break
        }
    }

    private func drop(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        // Break the stateUpdateHandler → connection retain cycle: the
        // handler closure captures the connection strongly and the cycle
        // would otherwise outlive cancel().
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    /// One receiveMessage call per datagram; the loop continues per connection
    /// until it fails or is cancelled (the listener opens a fresh connection
    /// for the next remote/datagram as needed).
    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                if let data, !data.isEmpty {
                    self.touch(connection)
                    self.ingest(data)
                    self.receive(on: connection)
                } else if error == nil {
                    self.receive(on: connection)
                } else {
                    self.drop(connection)
                }
            }
        }
    }

    /// Marks a connection as active (feeds the idle sweep).
    private func touch(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)]?.lastActivity = Date()
    }

    private func ingest(_ data: Data) {
        // Size cap before parse AND archive: an oversized datagram is hostile
        // or corrupt and must cost neither.
        guard data.count <= Self.maxDatagramBytes else {
            recordAnomaly { $0.oversizeDatagrams += 1 }
            return
        }
        archiveIfEnabled(data)
        onDatagram?()
        guard let text = String(data: data, encoding: .utf8) else {
            recordAnomaly { $0.invalidUTF8Datagrams += 1 }
            return
        }
        // Observation surface: the raw datagram first (truncated — a flooder
        // must not write unbounded log lines), then what the parser made of
        // it. The raw FREQ value is shown exactly as received: the
        // 10-Hz-vs-MHz question is what this channel exists to answer.
        BridgeLog.shared.info("UDP In: \(data.count) bytes: \(Self.truncated(text))")

        // Universal format sniffing — RUMlogNG's format selector (N1MM /
        // ADIF / BEIDES) decides what arrives, and BEIDES mixes both formats
        // into the same target (observed live 24.12.2026). VarAC/Log4OM send
        // ADIF on N1MM-style ports and WSJT-X broadcasts raw ADIF, so all
        // three shapes are handled here.
        let lower = text.lowercased()
        if lower.contains("<contactinfo") || lower.contains("<contactdelete")
            || lower.contains("<contactreplace") {
            let result = n1mmParser.parse(text)
            BridgeLog.shared.info("UDP In: N1MM contactinfo — \(result.records.count) record(s), \(result.deletions.count) deletion(s), \(result.replacements.count) replacement(s).")
            if !result.records.isEmpty { onRecords?(result.records) }
            if !result.deletions.isEmpty { onDeletions?(result.deletions) }
            if !result.replacements.isEmpty { onReplacements?(result.replacements) }
            return
        }

        let adifText: String
        if let envelope = Self.envelopePayload(in: text) {
            let version = envelope.appVersion.isEmpty ? "unknown app" : envelope.appVersion
            BridgeLog.shared.info("UDP In: QsoLoggedInfoAdif envelope (\(version)) — \(envelope.adif.count) bytes ADIF payload.")
            adifText = envelope.adif
        } else {
            // Raw ADIF datagram (WSJT-X "logged contact ADIF broadcast" style).
            adifText = text
        }
        let result = adifParser.parse(adifText)
        if result.records.isEmpty {
            BridgeLog.shared.info("UDP In: no records parsed.")
        } else {
            for record in result.records {
                BridgeLog.shared.info("UDP In: parsed \(Self.summary(for: record))")
            }
            onRecords?(result.records)
        }
        if !result.trailingFragment.isEmpty {
            // A fragment without <EOR> means the sender does not keep
            // datagrams self-contained — key observation data for the
            // routing decision.
            BridgeLog.shared.info("UDP In: trailing fragment without <EOR>: \(Self.truncated(result.trailingFragment))")
        }
    }

    // MARK: - Observation helpers (testable)

    /// One-line summary per parsed record: call, the frequency EXACTLY as
    /// received (falls back to the derived band when FREQ is absent), mode
    /// and QSO time.
    static func summary(for record: AdifRecord) -> String {
        let freq = record.rawFields["FREQ"] ?? ""
        let freqPart = freq.isEmpty ? "band=\(record.band)" : "freq=\(freq)"
        return "call=\(record.call) \(freqPart) mode=\(record.mode) qso=\(record.qsoDate) \(record.timeOn)"
    }

    /// Log-safe truncation: the raw datagram goes to the log for observation,
    /// but a flooder must not be able to write unbounded lines.
    static func truncated(_ text: String, maxLength: Int = 300) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength)) + "…"
    }

    /// Extracts the ADIF payload from a `QsoLoggedInfoAdif` XML envelope —
    /// RUMlogNG's ADIF broadcast wraps HTML-escaped ADIF (fields separated
    /// by spaces, lowercase `<eor>`) in an `<ADIF>` element. Returns nil for
    /// anything that is not such an envelope; the caller then parses the
    /// text directly (raw ADIF, WSJT-X style). The scanner tolerates the
    /// inter-field spaces and the case-insensitive `<eor>` (verified against
    /// a live RUMlogNG 6.6.2 datagram, 24.12.2026).
    static func envelopePayload(in text: String) -> (appVersion: String, adif: String)? {
        guard text.range(of: "<qsoLoggedInfoAdif", options: .caseInsensitive) != nil,
              let open = text.range(of: "<adif>", options: .caseInsensitive),
              let close = text.range(of: "</adif>", options: .caseInsensitive),
              open.upperBound <= close.lowerBound else { return nil }
        let escaped = String(text[open.upperBound..<close.lowerBound])
        return (appVersion: Self.appVersion(in: text), adif: Self.unescapeEntities(escaped))
    }

    /// HTML entity unescape for the escaped ADIF payload; `&amp;` last so
    /// escaped entity text ("&amp;lt;") survives as "&lt;" instead of "<".
    static func unescapeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func appVersion(in text: String) -> String {
        guard let open = text.range(of: "<appversion>", options: .caseInsensitive),
              let close = text.range(of: "</appversion>", options: .caseInsensitive),
              open.upperBound <= close.lowerBound else { return "" }
        return String(text[open.upperBound..<close.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Hardening

    /// Starts the idle sweep: once per minute, connections without a
    /// datagram for over `idleConnectionTimeout` are closed — UDP is
    /// stateless, the listener opens a fresh connection when the sender
    /// talks again.
    private func startHousekeeping() {
        guard housekeepingTimer == nil else { return }
        housekeepingTimer = Timer.scheduledTimer(
            withTimeInterval: Self.housekeepingInterval, repeats: true
        ) { [weak self] _ in
            Task { @MainActor in self?.housekeep() }
        }
    }

    private func housekeep() {
        guard isRunning else { return }
        sweepIdleConnections()
        flushAnomalies()
    }

    private func sweepIdleConnections() {
        let cutoff = Date().addingTimeInterval(-Self.idleConnectionTimeout)
        let stale = connections.values.filter { $0.lastActivity < cutoff }
        guard !stale.isEmpty else { return }
        for tracked in stale {
            drop(tracked.connection)
        }
        BridgeLog.shared.info("UDP In housekeeping: closed \(stale.count) idle connection(s) (no datagram for \(Int(Self.idleConnectionTimeout)) s).")
    }

    /// Counts an abnormal-traffic event; flushes a coalesced summary once the
    /// log window has expired.
    private func recordAnomaly(_ mutate: (inout AnomalyStats) -> Void) {
        if anomalyWindowStart == nil { anomalyWindowStart = Date() }
        mutate(&anomalies)
        flushAnomalies()
    }

    /// One summary line per window instead of one per event, so a flooder
    /// cannot flood the bridge log. Parse-diagnostics lines are deliberately
    /// NOT coalesced — they are the per-datagram observation.
    private func flushAnomalies(force: Bool = false) {
        guard let windowStart = anomalyWindowStart,
              force || Date().timeIntervalSince(windowStart) >= Self.anomalyLogWindow
        else { return }
        var parts: [String] = []
        if anomalies.oversizeDatagrams > 0 {
            parts.append("\(anomalies.oversizeDatagrams) oversize datagram(s) (> \(Self.maxDatagramBytes / 1024) KiB)")
        }
        if anomalies.invalidUTF8Datagrams > 0 {
            parts.append("\(anomalies.invalidUTF8Datagrams) non-UTF-8 datagram(s)")
        }
        if anomalies.evictedConnections > 0 {
            parts.append("\(anomalies.evictedConnections) connection eviction(s) (cap \(Self.maxConnections))")
        }
        if !parts.isEmpty {
            BridgeLog.shared.error("UDP In, last \(Int(Self.anomalyLogWindow)) s: \(parts.joined(separator: ", ")).")
        }
        anomalies = AnomalyStats()
        anomalyWindowStart = nil
    }

    // MARK: - Raw archive

    /// RX debug evidence only, opt-in ("Archive raw datagrams"): every
    /// datagram is archived unmodified, deliberately BEFORE parsing — a
    /// datagram that fails to parse is exactly the case this evidence exists
    /// for. No content filter: on the dedicated ADIF port everything that
    /// arrives is observation material.
    private func archiveIfEnabled(_ data: Data) {
        guard SettingsStore.shared.settings.adifUdpArchiveEnabled else { return }
        let dir = SettingsStore.shared.settings.adifUdpArchiveDirURL
            .appendingPathComponent(DateFormatter.directoryStamp.string(from: Date()),
                                   isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(DateFormatter.fileStamp.string(from: Date()))\(Self.archiveExtension(for: data))")
            try data.write(to: url, options: .atomic)
        } catch {
            BridgeLog.shared.error("Failed to archive UDP datagram: \(error.localizedDescription)")
        }
    }

    /// File extension by datagram shape: the two XML forms (N1MM contact
    /// blocks, QsoLoggedInfoAdif envelope) archive as `.xml`, raw ADIF as
    /// `.adif` — the archive is the debugging evidence, so the extension
    /// should tell the truth about the content. Non-UTF-8 falls back to
    /// `.dat`.
    static func archiveExtension(for data: Data) -> String {
        guard let text = String(data: data, encoding: .utf8) else { return ".dat" }
        let lower = text.lowercased()
        if lower.contains("<contactinfo") || lower.contains("<contactdelete")
            || lower.contains("<contactreplace") || lower.contains("<qsologgedinfoadif") {
            return ".xml"
        }
        return ".adif"
    }
}

private extension DateFormatter {
    static let directoryStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    /// Microsecond precision: several datagrams can arrive within one second.
    static let fileStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HHmmss-SSSSSS"
        return f
    }()
}
