import Foundation
import Network

/// RX channel "n1mm-udp": receives N1MM-compatible contact broadcasts
/// (`<contactinfo>`, `<contactreplace>`, `<contactdelete>` XML datagrams)
/// from RUMlogNG and delivers normalised records. Each datagram is
/// self-contained — no debounce, no fragment state.
///
/// The listener binds non-exclusively (`allowLocalEndpointReuse`, the
/// SO_REUSEADDR convention of the N1MM ecosystem) so other tools can share
/// the same broadcast port. Foreign packet types sent to the same port
/// (RadioInfo every ~10 s, Spot, AppInfo) are filtered by the parser's
/// root-element check and never surface as records or errors.
///
/// Resource hardening (review C-09): open datagram connections are capped;
/// when the cap is hit the oldest connection is evicted — never the new one,
/// so a flooder cycling remote ports cannot starve legitimate senders — and
/// a housekeeping timer closes connections idle for over five minutes.
/// Datagrams over the size cap are dropped before parse and archive, and
/// abnormal-traffic events are coalesced into one log summary per minute
/// instead of one line per event.
@preconcurrency import Network

@MainActor
final class UdpContactInfoChannel: RXChannel {
    let id = "n1mm-udp"

    var onRecords: (([AdifRecord]) -> Void)?
    var onState: ((ChannelState) -> Void)?
    /// Records parsed from inside `<contactreplace>` (edited contacts).
    var onReplacements: (([AdifRecord]) -> Void)?
    /// Deletion broadcasts (`<contactdelete>`, old-contact half of
    /// `<contactreplace>`).
    var onDeletions: (([ContactDeletion]) -> Void)?

    private let parser = N1MMContactInfoParser()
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
    /// log. Parser error lines are deliberately NOT coalesced; they are the
    /// per-datagram RX diagnostics.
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

    /// Resource-DoS guards (review C-09).
    private static let maxConnections = 64
    private static let maxDatagramBytes = 16 * 1024
    private static let housekeepingInterval: TimeInterval = 60
    private static let idleConnectionTimeout: TimeInterval = 5 * 60
    private static let anomalyLogWindow: TimeInterval = 60

    init(port: UInt16? = nil) {
        if let port {
            self.port = port
        } else {
            let configured = SettingsStore.shared.settings.udpPort
            self.port = (1...65535).contains(configured)
                ? UInt16(configured)
                : UInt16(AppSettings.default.udpPort)
        }
    }

    func start() {
        isRunning = true
        startHousekeeping()
        // Idempotent: repeated start() calls (settings events) must not stack
        // a second listener on the same port. Guard on the listener object,
        // not on the ready state: during `.preparing`/`.waiting` isListening
        // is still false and a second listener would be created.
        guard listener == nil else { return }
        startListener()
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

    // MARK: - Listener

    private func startListener() {
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            let message = "Invalid UDP port: \(port)"
            BridgeLog.shared.error(message)
            onState?(.failed(message))
            return
        }
        guard let listener = try? NWListener(using: parameters, on: endpointPort) else {
            let message = "Cannot create UDP listener on port \(port)"
            BridgeLog.shared.error(message)
            onState?(.failed(message))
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
        listener.start(queue: DispatchQueue(label: "pt7ms.udp.listener"))
        BridgeLog.shared.info("N1MM UDP listener starting on port \(port).")
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            isListening = true
            BridgeLog.shared.info("N1MM UDP listener bound to port \(port).")
            onState?(.up)
        case .failed(let error):
            isListening = false
            let message = "UDP listener failed on port \(port): \(error)"
            BridgeLog.shared.error(message)
            onState?(.failed(message))
        case .cancelled:
            isListening = false
        case .waiting(let error):
            // Typically EADDRINUSE — surface as failure, another process owns
            // the port (or an old app instance is still running).
            let message = "UDP listener waiting on port \(port): \(error)"
            BridgeLog.shared.error(message)
            onState?(.failed(message))
        default:
            break
        }
    }

    // MARK: - Datagrams

    private func accept(_ connection: NWConnection) {
        // Cap guard (review C-09): when the map is full, evict the oldest —
        // never reject the new connection, so a flooder cycling remote ports
        // cannot starve legitimate senders out.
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
        connection.start(queue: DispatchQueue(label: "pt7ms.udp.receive"))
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
        // Size cap before parse AND archive (review C-09): an oversized
        // datagram is hostile or corrupt and must cost neither.
        guard data.count <= Self.maxDatagramBytes else {
            recordAnomaly { $0.oversizeDatagrams += 1 }
            return
        }
        archiveIfEnabled(data)
        guard let text = String(data: data, encoding: .utf8) else {
            recordAnomaly { $0.invalidUTF8Datagrams += 1 }
            return
        }
        let result = parser.parse(text)
        if !result.records.isEmpty {
            BridgeLog.shared.info("N1MM UDP: parsed \(result.records.count) contact(s).")
            onRecords?(result.records)
        }
        // Deletions are forwarded before replacements: an edit's delete is
        // superseded by its own replacement, so the engine must see the
        // deletion first to be able to cancel it.
        if !result.deletions.isEmpty {
            BridgeLog.shared.info("N1MM UDP: parsed \(result.deletions.count) deletion(s).")
            onDeletions?(result.deletions)
        }
        if !result.replacements.isEmpty {
            BridgeLog.shared.info("N1MM UDP: parsed \(result.replacements.count) contact edit(s).")
            onReplacements?(result.replacements)
        }
    }

    // MARK: - Hardening (review C-09)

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
        BridgeLog.shared.info("N1MM UDP housekeeping: closed \(stale.count) idle connection(s) (no datagram for \(Int(Self.idleConnectionTimeout)) s).")
    }

    /// Counts an abnormal-traffic event; flushes a coalesced summary once the
    /// log window has expired.
    private func recordAnomaly(_ mutate: (inout AnomalyStats) -> Void) {
        if anomalyWindowStart == nil { anomalyWindowStart = Date() }
        mutate(&anomalies)
        flushAnomalies()
    }

    /// One summary line per window instead of one per event, so a flooder
    /// cannot flood the bridge log. Parser error lines are deliberately NOT
    /// coalesced — they are the per-datagram RX diagnostics (see
    /// `AnomalyStats`).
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
            BridgeLog.shared.error("N1MM UDP, last \(Int(Self.anomalyLogWindow)) s: \(parts.joined(separator: ", ")).")
        }
        anomalies = AnomalyStats()
        anomalyWindowStart = nil
    }

    // MARK: - Raw archive

    /// RX debug evidence only, opt-in (setting "Archive raw broadcasts
    /// (RX debug only)"): every contact-related datagram is archived
    /// unmodified, deliberately BEFORE parsing (owner decision 2026-12-15 on
    /// review C-11) — a datagram that later fails to parse is exactly the
    /// case this evidence exists for, so archiving only after a successful
    /// parse would discard precisely the most interesting files. Foreign spam
    /// (RadioInfo, Spot …) is skipped so the archive does not flood during
    /// idle periods.
    private func archiveIfEnabled(_ data: Data) {
        guard SettingsStore.shared.settings.udpArchiveEnabled else { return }
        guard let text = String(data: data, encoding: .utf8)?.lowercased(),
              text.contains("contactinfo") || text.contains("contactdelete")
                  || text.contains("contactreplace") else { return }
        let dir = SettingsStore.shared.settings.udpArchiveDirURL
            .appendingPathComponent(DateFormatter.directoryStamp.string(from: Date()),
                                   isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(DateFormatter.fileStamp.string(from: Date())).xml")
            try data.write(to: url, options: .atomic)
        } catch {
            BridgeLog.shared.error("Failed to archive UDP datagram: \(error.localizedDescription)")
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
