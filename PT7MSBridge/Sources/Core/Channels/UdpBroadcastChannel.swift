import Foundation

/// Universal UDP broadcast listener (design doc "UDP ADIF" +
/// "UDP-Listener-Rollen", decision 24.12.2026): one transport that sniffs
/// and parses ALL broadcast formats — N1MM `<contactinfo>`/
/// `<contactdelete>`/`<contactreplace>` XML, the `QsoLoggedInfoAdif` XML
/// envelope (RUMlogNG's ADIF broadcast wraps HTML-escaped ADIF, fields
/// space-separated, lowercase `<eor>`, FREQ in MHz) and raw ADIF (WSJT-X
/// style). RUMlogNG's format selector (N1MM / ADIF / BEIDES) decides what
/// arrives on the port, and BEIDES mixes both formats into the same target
/// (observed live 24.12.2026) — so the listener must cope with everything.
///
/// Two instances exist (role model "UDP-Listener-Rollen"):
/// - `n1mmFanoutListener()` — port 12060, role Fan-out: wired into the
///   FanoutEngine, uploads to the enabled cloud targets.
/// - `udpInListener()` — port 2333, role per live settings dispatch
///   (Observe/Ingest/Routing, design doc "UDP-Listener-Rollen").
///
/// The transport skeleton mirrors the proven N1MM listener (connection cap,
/// size cap, idle sweep, coalesced anomaly summaries, opt-in raw archive
/// before parse). Foreign N1MM-family XML (RadioInfo every ~10 s, Spot,
/// AppInfo, …) is silently skipped except for one coalesced anomaly summary
/// per window — the anti-flood behavior of the old listener, kept.
///
/// Edit/delete semantics exist only in the N1MM XML path — the envelope
/// and raw-ADIF shapes carry no delete protocol.
@preconcurrency import Network

/// One received datagram's observation summary — the Observe-mode
/// History row (26.12.2026). In-memory only, not persisted; the raw
/// archive holds the full datagram.
struct UdpDatagramInfo: Identifiable {
    let id = UUID()
    let receivedAt: Date
    let byteCount: Int
    /// Sniffed format label ("N1MM contactinfo", "QsoLoggedInfoAdif
    /// envelope", "ADIF").
    let kindLabel: String
    /// Short content hint: the parsed call (single QSO) or the
    /// contactinfo counts; nil when nothing parsed.
    let detail: String?
}

@MainActor
final class UdpBroadcastChannel {
    let id: String

    enum State: Equatable {
        case disabled, listening, failed(String)
    }

    /// Datagram shape as sniffed from the text.
    enum DatagramKind {
        case n1mmContact  // contactinfo / contactdelete / contactreplace XML
        case envelope     // QsoLoggedInfoAdif XML envelope (escaped ADIF payload)
        case foreignXML   // other N1MM-family XML (RadioInfo, Spot, AppInfo, …)
        case rawAdif      // plain ADIF text (WSJT-X style)
    }

    /// Per-instance configuration: which settings feed the listener and how
    /// it labels itself in the bridge log.
    struct Config {
        let id: String
        let logPrefix: String
        /// Fallback when the configured port is out of range (12060 / 2333).
        let fallbackPort: UInt16
        let settingsProvider: () -> UdpBroadcastSettings
    }

    struct UdpBroadcastSettings {
        let enabled: Bool
        let port: Int
        let archiveEnabled: Bool
        let archiveDirURL: URL
    }

    let config: Config

    /// Listener state for the status model (mirrors FanoutEngine.FanoutState).
    var onStateChange: ((State) -> Void)?
    /// Fired once per ingested datagram (drives received/last-received UI).
    var onDatagram: (() -> Void)?
    /// Observe surface (26.12.2026): one summary per ingested datagram for
    /// the Observe-mode History (time, size, format, content hint).
    var onDatagramInfo: ((UdpDatagramInfo) -> Void)?
    /// Hub wire-in — Fan-out role: records from every parsed datagram, with
    /// the sniffed kind (the Ingest role labels its History entries with it).
    var onRecords: (([AdifRecord], DatagramKind) -> Void)?
    /// Hub wire-in — N1MM deletion broadcasts (contactinfo XML path only).
    var onDeletions: (([ContactDeletion]) -> Void)?
    /// Hub wire-in — N1MM edit replacements (contactinfo XML path only).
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
        var emptyDatagrams = 0
        var evictedConnections = 0
        var foreignDatagrams = 0
    }
    private var anomalies = AnomalyStats()
    private var anomalyWindowStart: Date?
    private var isRunning = false
    private var isListening = false
    private var port: UInt16

    /// Resource-DoS guards (same values as the proven N1MM listener).
    private static let maxConnections = 64
    private static let maxDatagramBytes = 16 * 1024
    private static let housekeepingInterval: TimeInterval = 60
    private static let idleConnectionTimeout: TimeInterval = 5 * 60
    private static let anomalyLogWindow: TimeInterval = 60

    init(config: Config) {
        self.config = config
        self.id = config.id
        self.port = Self.validatedPort(config.settingsProvider().port,
                                       fallback: config.fallbackPort)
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

    // MARK: - Settings

    /// Reacts to settings changes: enables/disables the listener, applies a
    /// changed port. Self-contained — the owner (engine or app delegate)
    /// only drives the lifecycle, the channel owns its settings reaction.
    private func observeSettingsChange() {
        NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applySettings() }
        }
    }

    private func applySettings() {
        guard isRunning else { return }
        let settings = config.settingsProvider()
        guard settings.enabled else {
            if listener != nil || isListening {
                listener?.cancel()
                listener = nil
                isListening = false
            }
            onStateChange?(.disabled)
            return
        }
        let newPort = Self.validatedPort(settings.port, fallback: config.fallbackPort)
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

    private static func validatedPort(_ configured: Int, fallback: UInt16) -> UInt16 {
        (1...65535).contains(configured) ? UInt16(configured) : fallback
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
        listener.start(queue: DispatchQueue(label: "pt7ms.udpbroadcast.listener"))
        BridgeLog.shared.info("\(config.logPrefix) listener starting on port \(port).")
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            isListening = true
            BridgeLog.shared.info("\(config.logPrefix) listener bound to port \(port).")
            onStateChange?(.listening)
        case .failed(let error):
            isListening = false
            let message = "\(config.logPrefix) listener failed on port \(port): \(error)"
            BridgeLog.shared.error(message)
            onStateChange?(.failed(message))
        case .cancelled:
            isListening = false
        case .waiting(let error):
            // Typically EADDRINUSE — surface as failure, another process owns
            // the port (or an old app instance is still running).
            let message = "\(config.logPrefix) listener waiting on port \(port): \(error)"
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
        connection.start(queue: DispatchQueue(label: "pt7ms.udpbroadcast.receive"))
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
                    if data != nil {
                        // A 0-byte datagram: legal UDP, nothing to parse —
                        // counted, not silently dropped (TC3 finding
                        // 29.12.2026; coalesced like the other anomalies
                        // so a flood cannot flood the log).
                        self.recordAnomaly { $0.emptyDatagrams += 1 }
                    }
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
        guard let text = String(data: data, encoding: .utf8) else {
            recordAnomaly { $0.invalidUTF8Datagrams += 1 }
            return
        }
        let kind = Self.classify(text)
        guard kind != .foreignXML else {
            // Foreign N1MM-family XML (RadioInfo every ~10 s, Spot, AppInfo,
            // …): not an error, not archived, not counted — one coalesced
            // summary per window keeps the log clean without hiding the
            // traffic.
            recordAnomaly { $0.foreignDatagrams += 1 }
            return
        }
        archiveIfEnabled(data, kind: kind)
        onDatagram?()
        // Observation surface: the raw datagram first (truncated — a flooder
        // must not write unbounded log lines), with the sniffed format label.
        // The raw FREQ value is shown exactly as received: the
        // 10-Hz-vs-MHz question is what this channel exists to answer.
        BridgeLog.shared.info("\(config.logPrefix): \(data.count) bytes [\(Self.kindLabel(kind))]: \(Self.truncated(text))")
        var detail: String?
        switch kind {
        case .n1mmContact:
            let result = n1mmParser.parse(text)
            BridgeLog.shared.info("\(config.logPrefix): N1MM contactinfo — \(result.records.count) record(s), \(result.deletions.count) deletion(s), \(result.replacements.count) replacement(s)\(result.skippedSuffix).")
            detail = Self.contactObserveDetail(records: result.records,
                                               deletionCount: result.deletions.count,
                                               replacementCount: result.replacements.count)
            if !result.records.isEmpty { onRecords?(result.records, kind) }
            if !result.deletions.isEmpty { onDeletions?(result.deletions) }
            if !result.replacements.isEmpty { onReplacements?(result.replacements) }
        case .envelope:
            guard let envelope = Self.envelopePayload(in: text) else {
                BridgeLog.shared.error("\(config.logPrefix): envelope detected but payload extraction failed.")
                onDatagramInfo?(UdpDatagramInfo(receivedAt: Date(), byteCount: data.count,
                                                kindLabel: Self.kindLabel(kind),
                                                detail: "payload extraction failed"))
                return
            }
            BridgeLog.shared.info("\(config.logPrefix): QsoLoggedInfoAdif envelope (\(envelope.appVersion)) — \(envelope.adif.count) bytes ADIF payload.")
            // Readable field view: the raw line shows the escaped envelope
            // (faithful to the wire), this line shows the unescaped ADIF.
            BridgeLog.shared.info("\(config.logPrefix): ADIF payload: \(Self.truncated(envelope.adif))")
            let result = adifParser.parse(envelope.adif)
            detail = Self.adifObserveDetail(for: result.records)
            emitAdif(result, kind: kind)
        case .rawAdif:
            let result = adifParser.parse(text)
            detail = Self.adifObserveDetail(for: result.records)
            emitAdif(result, kind: kind)
        case .foreignXML:
            break // handled above
        }
        // Observe surface (26.12.2026): one summary row per ingested
        // datagram — the Observe-mode History shows what arrived without
        // routing anything.
        onDatagramInfo?(UdpDatagramInfo(receivedAt: Date(), byteCount: data.count,
                                        kindLabel: Self.kindLabel(kind), detail: detail))
    }

    private func emitAdif(_ result: FormatParseResult, kind: DatagramKind) {
        if result.records.isEmpty {
            BridgeLog.shared.info("\(config.logPrefix): no records parsed\(result.skippedSuffix).")
        } else {
            for record in result.records {
                BridgeLog.shared.info("\(config.logPrefix): parsed \(Self.summary(for: record))")
            }
            onRecords?(result.records, kind)
        }
        if !result.trailingFragment.isEmpty {
            // A fragment without <EOR> means the sender does not keep
            // datagrams self-contained — key observation data for the
            // routing decision.
            BridgeLog.shared.info("\(config.logPrefix): trailing fragment without <EOR>: \(Self.truncated(result.trailingFragment))")
        }
    }

    // MARK: - Observe detail (testable)

    /// Observe-History detail for a contactinfo datagram: the first
    /// record's call/band/mode when a single QSO arrived (same shape as
    /// the ADIF detail), otherwise the non-zero counts. Internal for
    /// unit tests.
    static func contactObserveDetail(records: [AdifRecord], deletionCount: Int,
                                     replacementCount: Int) -> String? {
        if records.count == 1 && deletionCount == 0 && replacementCount == 0 {
            return adifObserveDetail(for: records)
        }
        var parts: [String] = []
        if !records.isEmpty { parts.append("\(records.count) QSO") }
        if deletionCount > 0 { parts.append("\(deletionCount) deletion(s)") }
        if replacementCount > 0 { parts.append("\(replacementCount) replacement(s)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Observe-History detail for an ADIF datagram: the first record's
    /// call/band/mode. Internal for unit tests.
    static func adifObserveDetail(for records: [AdifRecord]) -> String? {
        guard let record = records.first else { return nil }
        var parts = [record.call]
        if !record.band.isEmpty { parts.append(record.band) }
        if !record.mode.isEmpty { parts.append(record.mode) }
        return parts.joined(separator: " ")
    }

    // MARK: - Format sniffing (testable)

    /// Sniffs the datagram shape. Order matters: the contactinfo check runs
    /// first (the envelope's escaped payload cannot false-positive it — the
    /// ADIF inside is HTML-escaped), then the envelope, then the XML
    /// declaration as the foreign-XML marker (RadioInfo, Spot, AppInfo, …),
    /// and everything else is treated as raw ADIF.
    static func classify(_ text: String) -> DatagramKind {
        let lower = text.lowercased()
        if lower.contains("<contactinfo") || lower.contains("<contactdelete")
            || lower.contains("<contactreplace") { return .n1mmContact }
        if lower.contains("<qsologgedinfoadif") { return .envelope }
        if lower.contains("<?xml") { return .foreignXML }
        return .rawAdif
    }

    static func kindLabel(_ kind: DatagramKind) -> String {
        switch kind {
        case .n1mmContact: return "N1MM contactinfo"
        case .envelope: return "QsoLoggedInfoAdif envelope"
        case .foreignXML: return "foreign XML"
        case .rawAdif: return "raw ADIF"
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
        BridgeLog.shared.info("\(config.logPrefix) housekeeping: closed \(stale.count) idle connection(s) (no datagram for \(Int(Self.idleConnectionTimeout)) s).")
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
        if anomalies.emptyDatagrams > 0 {
            parts.append("\(anomalies.emptyDatagrams) empty datagram(s) ignored")
        }
        if anomalies.evictedConnections > 0 {
            parts.append("\(anomalies.evictedConnections) connection eviction(s) (cap \(Self.maxConnections))")
        }
        if anomalies.foreignDatagrams > 0 {
            parts.append("\(anomalies.foreignDatagrams) foreign XML datagram(s) skipped")
        }
        if !parts.isEmpty {
            BridgeLog.shared.error("\(config.logPrefix), last \(Int(Self.anomalyLogWindow)) s: \(parts.joined(separator: ", ")).")
        }
        anomalies = AnomalyStats()
        anomalyWindowStart = nil
    }

    // MARK: - Raw archive

    /// RX debug evidence only, opt-in: classified datagrams are archived
    /// unmodified, deliberately BEFORE parsing — a datagram that fails to
    /// parse is exactly the case this evidence exists for. Foreign XML is
    /// skipped before this point (anti-flood). The file extension tells the
    /// truth about the content (`.xml` for the two XML shapes, `.adif` for
    /// raw ADIF).
    private func archiveIfEnabled(_ data: Data, kind: DatagramKind) {
        let settings = config.settingsProvider()
        guard settings.archiveEnabled else { return }
        let dir = settings.archiveDirURL
            .appendingPathComponent(DateFormatter.directoryStamp.string(from: Date()),
                                   isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(DateFormatter.fileStamp.string(from: Date()))\(Self.archiveExtension(for: kind))")
            try data.write(to: url, options: .atomic)
        } catch {
            BridgeLog.shared.error("Failed to archive UDP datagram: \(error.localizedDescription)")
        }
    }

    /// File extension by datagram shape: the two XML forms (N1MM contact
    /// blocks, QsoLoggedInfoAdif envelope) archive as `.xml`, raw ADIF as
    /// `.adif` — the archive is the debugging evidence, so the extension
    /// should tell the truth about the content.
    static func archiveExtension(for kind: DatagramKind) -> String {
        switch kind {
        case .n1mmContact, .envelope: return ".xml"
        case .rawAdif: return ".adif"
        case .foreignXML: return ".dat" // never archived — defensive
        }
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

// MARK: - Instances (role model "UDP-Listener-Rollen")

extension UdpBroadcastChannel {
    /// The fan-out listener (port 12060): N1MM contact broadcasts from
    /// RUMlogNG & friends — wired into the FanoutEngine (role: Fan-out).
    static func n1mmFanoutListener() -> UdpBroadcastChannel {
        UdpBroadcastChannel(config: UdpBroadcastChannel.Config(
            id: "n1mm-udp",
            logPrefix: "N1MM UDP",
            fallbackPort: 12060,
            settingsProvider: {
                let s = SettingsStore.shared.settings
                return UdpBroadcastChannel.UdpBroadcastSettings(
                    enabled: s.udpEnabled,
                    port: s.udpPort,
                    archiveEnabled: s.udpArchiveEnabled,
                    archiveDirURL: s.udpArchiveDirURL)
            }))
    }

    /// The UDP In listener (port 2333): receives whatever the logger
    /// broadcasts and hands the records to the live role dispatch (design
    /// doc "UDP-Listener-Rollen") — Observe logs only, Ingest imports into
    /// RUMlogNG, Routing feeds the cloud logbooks directly.
    static func udpInListener() -> UdpBroadcastChannel {
        UdpBroadcastChannel(config: UdpBroadcastChannel.Config(
            id: "udp-in",
            logPrefix: "UDP In",
            fallbackPort: 2333,
            settingsProvider: {
                let s = SettingsStore.shared.settings
                return UdpBroadcastChannel.UdpBroadcastSettings(
                    enabled: s.adifUdpEnabled,
                    port: s.adifUdpPort,
                    archiveEnabled: s.adifUdpArchiveEnabled,
                    archiveDirURL: s.adifUdpArchiveDirURL)
            }))
    }
}
