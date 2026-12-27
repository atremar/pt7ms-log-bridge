import Foundation

/// TX channel for the Clublog REST API v1 (fan-out route). Phase 2
/// (23.12.2026) adds delete mirroring: every upload retains the qsoid
/// the API returns (`remoteID`), deletions remove the QSO via
/// `DELETE /qso/{qsoid}`. Uploads run strictly sequentially, one
/// `POST /api/v1/qso` per QSO, paced above one per second so the
/// account's 60-requests-per-minute allowance is never tripped (a batch
/// endpoint exists if backlogs ever need it). Auth is a single bearer
/// token (`cl_…`, Clublog → Settings → API) serving every callsign on
/// the account; the log is picked per record via STATION_CALLSIGN. The
/// legacy realtime.php/putlogs.php APIs are closed to new projects and
/// are not used. Request building and response classification live
/// here; sequencing (queue, pacing, gates) lives in the shared
/// SequencedTXQueue (design doc "Gemeinsame Cloud-TX-Bausteine").
@MainActor
final class ClubLogTX: CloudTXChannel, DeleteMirroringTX, PresenceCheckingTX {

    let id = "clublog"

    /// Engine hook: records whose store state changed while queued are
    /// skipped instead of uploaded twice.
    var shouldUpload: ((AdifRecord) -> Bool)?
    /// Resolves the API token (KeychainStore). Injectable so unit tests
    /// never touch the real Keychain.
    var tokenProvider: () -> String? = { KeychainStore.loadClubLogToken() }
    /// Resolves the retained server-side record ID (qsoid) for delete
    /// mirroring; wired by the engine to the fan-out store.
    var remoteIDProvider: ((AdifRecord) -> String?)?

    /// Event callback, delegated to the shared queue.
    var onEvent: ((TXUploadEvent) -> Void)? {
        get { queue.onEvent }
        set { queue.onEvent = newValue }
    }

    /// Log selection outcome for one record: the log's callsign, or the
    /// reason the queue must halt (user-facing message).
    enum LogResolution: Equatable {
        case call(String)
        case halt(String)
    }

    /// Log selection for one record: the QSO's STATION_CALLSIGN (from the
    /// N1MM `<mycall>` element) names the log, which must belong to the
    /// token's account. Static for unit tests (no Keychain, no network).
    static func resolveCall(for record: AdifRecord) -> LogResolution {
        guard let callsign = record.rawFields["STATION_CALLSIGN"],
              !callsign.isEmpty else {
            return .halt("Record for \(record.call) has no STATION_CALLSIGN — no Clublog log selectable")
        }
        return .call(callsign)
    }

    private static let endpoint = "https://clublog.org/api/v1/qso"
    /// QSO query endpoint (File-In Compare): one request carries up to 100
    /// filters, each filter returns its matching QSOs (at most 100).
    private static let queryEndpoint = "https://clublog.org/api/v1/logs"
    /// Bundle version for the user agent; falls back to 1.0 outside a
    /// bundled app (e.g. unit tests).
    private static let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    /// >1 s keeps the account's 60-requests-per-minute allowance untripped.
    private static let pacing: TimeInterval = 1.2
    /// Filters per query request (API maximum).
    private static let queryFilterLimit = 100
    /// A filter answer of exactly this many QSOs may be clipped — the view
    /// proves nothing then (same honesty rule as the QRZ page cap).
    private static let queryAnswerCap = 100
    /// The `from`/`to` window around a QSO's time: wide enough for TIME_ON
    /// formatting differences between loggers, narrow enough to keep the
    /// answer small.
    private static let queryWindow: TimeInterval = 5 * 60
    /// Contact-time match tolerance between the file record and a query
    /// answer (same value as the QRZ presence check).
    private static let timeMatchTolerance: TimeInterval = 90

    /// Identifiable user agent (Clublog bans generic or spoofed agents).
    /// The API requires the callsign of the operator whose token is being
    /// used, in parentheses after product/version — the software author's
    /// callsign is not a substitute when someone else runs the app. The
    /// callsign is supplied per request: the log's callsign (the QSO's
    /// STATION_CALLSIGN) belongs to the token's account, otherwise the
    /// upload fails with 403 anyway.
    static func userAgent(for callsign: String) -> String {
        "PT7MSBridge/\(appVersion) (\(callsign))"
    }

    private let session: URLSession
    private let queue = SequencedTXQueue(pacing: ClubLogTX.pacing)
    /// Guards the batch path: a second offer while a batch is in flight
    /// enqueues per-record (the queue serializes behind the batch; the
    /// store gate skips what the batch already uploaded).
    private var batchInFlight = false

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - TXChannel

    func send(_ records: [AdifRecord]) throws {
        // The API rule (Club Log LLM page, 26.12.2026): a backlog of
        // contacts is a batch, not one POST /qso per contact. More than
        // one record in one offer goes as POST /qso/batch (100 per
        // request); the live single QSO stays on the per-record path.
        if records.count > 1, !batchInFlight {
            sendAsBatch(records)
            return
        }
        queue.enqueue(records: records, gate: shouldUpload) { [weak self] record in
            await self?.upload(record) ?? .skipped
        }
    }

    /// Drops queued work (settings change, auth halt). Store states are
    /// untouched — pending records stay pending and can be re-offered later.
    func reset() {
        queue.reset()
    }

    // MARK: - Batch upload (the backfill path)

    /// The API rule: a backlog is a batch, not one POST /qso per contact.
    /// The batch runs as one queue operation (serialized with the live
    /// uploads); the per-item results map to upload events.
    private func sendAsBatch(_ records: [AdifRecord]) {
        batchInFlight = true
        queue.enqueueBatch { [weak self] in
            guard let self else { return .completed }
            defer { batchInFlight = false }
            await uploadInBatches(records)
            return .completed
        }
    }

    /// POST /qso/batch in chunks of 100: one request per chunk, the
    /// per-item results mapped to upload events. 429 waits the whole
    /// Retry-After and retries the chunk once (the API discipline).
    private func uploadInBatches(_ records: [AdifRecord]) async {
        guard let token = tokenProvider(), !token.isEmpty else {
            queue.onEvent?(.authHalt(message: "No Clublog API token — set it in TX → Clublog → Settings"))
            return
        }
        let chunks = stride(from: 0, to: records.count, by: Self.batchLimit).map {
            Array(records[$0..<min($0 + Self.batchLimit, records.count)])
        }
        for chunk in chunks {
            // The gate: the store states may have changed while the batch
            // waited behind other queue work.
            let sendable = chunk.filter { shouldUpload?($0) ?? true }
            guard !sendable.isEmpty else { continue }
            do {
                try await Task.sleep(nanoseconds: UInt64(ClubLogTX.pacing * 1_000_000_000))
            } catch {
                BridgeLog.shared.error("Clublog batch pacing interrupted: \(error.localizedDescription)")
            }
            guard let body = Self.batchBody(records: sendable) else {
                for record in sendable {
                    queue.onEvent?(.recordFailed(record: record, message: "Failed to encode the Clublog batch body"))
                }
                continue
            }
            // The user agent carries the log's callsign (the API rule); a
            // mixed-callsign chunk names the first record's log.
            let callsign = sendable.first.flatMap { $0.rawFields["STATION_CALLSIGN"] } ?? ""
            do {
                var (statusCode, data, retryAfter) = try await post(body, callsign: callsign, token: token)
                if statusCode == 429 {
                    // The API discipline: wait the whole Retry-After, then
                    // try the chunk once.
                    let wait = retryAfter
                        ?? Self.parse(data)?.error?.details?.retryAfter.map { TimeInterval($0) }
                        ?? 60
                    BridgeLog.shared.info("Clublog: batch rate limited — waiting \(Int(wait)) s.")
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    (statusCode, data, retryAfter) = try await post(body, callsign: callsign, token: token)
                }
                if let failure = Self.queryFailure(statusCode: statusCode, body: data, retryAfter: retryAfter) {
                    // 401/403 halt like the single path; 444 bans; the rest
                    // stays retryable (the records stay pending).
                    if statusCode == 401 || statusCode == 403 {
                        queue.onEvent?(.authHalt(message: failure))
                    } else if statusCode == 444 {
                        queue.onEvent?(.banned(message: failure))
                    } else {
                        for record in sendable {
                            queue.onEvent?(.retryableFailure(record: record, message: failure, retryAfter: nil))
                        }
                    }
                    continue
                }
                guard let results = Self.parseBatchResponse(data) else {
                    // Live verification (the query-endpoint pattern): the
                    // raw sample shows the actual response shape.
                    let sample = String(decoding: data.prefix(300), as: UTF8.self)
                    BridgeLog.shared.error("Clublog: unrecognized batch response — \(sample)")
                    for record in sendable {
                        queue.onEvent?(.retryableFailure(record: record, message: "Unrecognized Clublog batch response", retryAfter: nil))
                    }
                    continue
                }
                emitBatchResults(results, records: sendable)
            } catch {
                for record in sendable {
                    queue.onEvent?(.retryableFailure(record: record, message: error.localizedDescription, retryAfter: nil))
                }
            }
        }
    }

    /// Maps the batch reply's per-item results to upload events (the
    /// results are in request order): created/duplicate/updated upload
    /// (the qsoid retained); dropped/rejected mark the record failed.
    private func emitBatchResults(_ results: [BatchItemResult], records: [AdifRecord]) {
        if results.count != records.count {
            BridgeLog.shared.error("Clublog: batch results \(results.count) != records \(records.count) — the unpaired records stay pending.")
        }
        for (record, item) in zip(records, results) {
            switch item.status {
            case "created", "duplicate", "updated":
                queue.onEvent?(.uploaded(record: record, detail: item.status,
                                         remoteID: item.qsoid.map(String.init)))
            default:
                queue.onEvent?(.recordFailed(record: record,
                                             message: item.message ?? item.status))
            }
        }
    }

    // MARK: - Delete mirroring (phase 2)

    /// Queues delete operations; deletes bypass the pending-upload gate
    /// (the record is being removed, not uploaded).
    func sendDeletes(_ records: [AdifRecord]) throws {
        queue.enqueue(records: records, gate: nil) { [weak self] record in
            await self?.deleteStep(record) ?? .skipped
        }
    }

    /// Removes queued (not yet started) delete operations for the given
    /// record keys. An edit's replacement supersedes the preceding delete.
    @discardableResult
    func cancelDeletes(keys: Set<String>) -> Int {
        queue.cancelOperations(matching: keys)
    }

    /// One delete through log selection, the token check and the DELETE.
    /// A record without a retained qsoid (uploaded before phase 2) fails
    /// with instructions — RUMlogNG is the SSOT: re-saving the QSO there
    /// re-uploads it and retains a fresh qsoid, then delete again.
    private func deleteStep(_ record: AdifRecord) async -> SequencedTXQueue.Step {
        let resolution = Self.resolveCall(for: record)
        guard case .call(let callsign) = resolution else {
            if case .halt(let message) = resolution {
                return .halted(message)
            }
            return .skipped
        }
        guard let token = tokenProvider(), !token.isEmpty else {
            return .halted("No Clublog API token — set it in TX → Clublog → Settings")
        }
        guard let qsoid = remoteIDProvider?(record).flatMap(Int.init) else {
            return .performed(.deleteFailed(
                record: record,
                message: "No qsoid retained (uploaded before phase 2) — re-save the QSO in the source logger to re-upload it, then delete again"))
        }
        BridgeLog.shared.info("Clublog: deleting \(record.call) (\(record.band) \(record.mode)) as \(callsign), qsoid \(qsoid).")
        return .performed(await performDelete(record, callsign: callsign, qsoid: qsoid, token: token))
    }

    /// `DELETE /qso/{qsoid}` — the qsoid is the only selector (no callsign,
    /// no body per the API rules); the user agent still carries the log's
    /// callsign.
    private func performDelete(_ record: AdifRecord, callsign: String,
                               qsoid: Int, token: String) async -> TXUploadEvent {
        do {
            let (statusCode, data, retryAfter) = try await delete(qsoid: qsoid, callsign: callsign, token: token)
            return Self.deleteEvent(for: statusCode, body: data, retryAfter: retryAfter, record: record)
        } catch {
            return .deleteRetryable(record: record, message: error.localizedDescription, retryAfter: nil)
        }
    }

    /// Classifies one DELETE response. Static for unit tests (no network).
    /// 200 with status `deleted` is the confirmation; 404 means the qsoid
    /// is not in a log this account holds — with our own retained id that
    /// is "already gone", an idempotent success (same semantics as
    /// qrz.com's "none found").
    static func deleteEvent(for statusCode: Int, body: Data, retryAfter: TimeInterval?,
                            record: AdifRecord) -> TXUploadEvent {
        let parsed = parse(body)
        let errorMessage = parsed?.error?.message
        let bodyRetryAfter = parsed?.error?.details?.retryAfter.map { TimeInterval($0) }
        switch statusCode {
        case 200:
            if parsed?.status == "deleted" {
                return .deleted(record: record)
            }
            // A 200 without the deleted status is no proof of removal.
            return .deleteFailed(record: record,
                                 message: parsed?.message ?? errorMessage ?? "Unexpected Clublog response")
        case 404:
            BridgeLog.shared.info("Clublog: delete for \(record.call) — qsoid already absent (idempotent success).")
            return .deleted(record: record)
        case 401, 403:
            return .authHalt(message: errorMessage ?? "HTTP \(statusCode) — token rejected")
        case 429:
            return .deleteRetryable(record: record, message: errorMessage ?? "Rate limited by Clublog",
                                    retryAfter: retryAfter ?? bodyRetryAfter)
        case 444:
            // No body: the account is at least twenty times over an
            // allowance. Stop — no retry, no new connection.
            return .banned(message: "Clublog closed the connection (HTTP 444) — limit massively exceeded")
        default:
            return .deleteRetryable(record: record, message: errorMessage ?? "HTTP \(statusCode)",
                                    retryAfter: retryAfter ?? bodyRetryAfter)
        }
    }

    // MARK: - Upload

    /// One record through log selection, the token check and the POST.
    /// Missing credentials halt the queue like an auth problem — records
    /// stay pending and the engine re-offers them after the next settings
    /// change. Marking them failed instead would trap them: failed records
    /// are not re-offered automatically.
    private func upload(_ record: AdifRecord) async -> SequencedTXQueue.Step {
        let resolution = Self.resolveCall(for: record)
        guard case .call(let callsign) = resolution else {
            if case .halt(let message) = resolution {
                return .halted(message)
            }
            return .skipped
        }
        guard let token = tokenProvider(), !token.isEmpty else {
            return .halted("No Clublog API token — set it in TX → Clublog → Settings")
        }
        BridgeLog.shared.info("Clublog: uploading \(record.call) (\(record.band) \(record.mode)) as \(callsign).")
        return .performed(await performInsert(record, callsign: callsign, token: token))
    }

    private struct ClubLogResponse: Decodable {
        var status: String?
        var qsoid: Int?
        var message: String?
        var warning: String?
        /// Error replies wrap their payload (verified 23.12.2026):
        /// `{"error":{"code","message","details"}}` — the human-readable
        /// reason lives in `error.message`, not at the top level.
        var error: ClubLogErrorBody?
    }

    private struct ClubLogErrorBody: Decodable {
        var code: String?
        var message: String?
        var details: ClubLogErrorDetails?
    }

    private struct ClubLogErrorDetails: Decodable {
        /// e.g. `{"retry_after": 60}` on HTTP 429 (mirrors the header).
        var retryAfter: Double?

        enum CodingKeys: String, CodingKey {
            case retryAfter = "retry_after"
        }
    }

    /// Request body: the log's callsign plus the full ADIF record as one
    /// string (the API accepts a single record in `adif`). Encoding a plain
    /// two-string object cannot fail in practice; a nil return is handled
    /// by the caller as a retryable failure.
    /// The batch chunk size (the API rule: at most 100 items per request).
    static let batchLimit = 100

    /// Batch request body (the API rule: a backlog is a batch, not one
    /// POST /qso per contact): one item per record, the same object shape
    /// as POST /qso — the log's callsign plus the record's ADIF. A record
    /// without a STATION_CALLSIGN goes with an empty call and is rejected
    /// per item (one rejected item does not undo the others). Static for
    /// unit tests.
    static func batchBody(records: [AdifRecord]) -> Data? {
        struct Body: Encodable {
            var qsos: [Item]
        }
        struct Item: Encodable {
            var call: String
            var adif: String
        }
        guard !records.isEmpty else { return nil }
        let items = records.map { Item(call: $0.rawFields["STATION_CALLSIGN"] ?? "", adif: $0.adifText) }
        return try? JSONEncoder().encode(Body(qsos: items))
    }

    /// One item's answer from the batch reply (the results are in request
    /// order). Static for unit tests.
    struct BatchItemResult: Equatable {
        var status: String
        var qsoid: Int?
        var message: String?
    }

    /// Decodes the batch reply: `{"results":[{"status":...,"qsoid":...}]}`.
    /// Returns nil when the shape is not understood. Static for unit tests.
    static func parseBatchResponse(_ body: Data) -> [BatchItemResult]? {
        struct Reply: Decodable {
            var results: [Item]?
        }
        struct Item: Decodable {
            var status: String?
            var qsoid: Int?
            var message: String?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: body),
              let results = reply.results, !results.isEmpty else { return nil }
        return results.map { BatchItemResult(status: $0.status ?? "",
                                             qsoid: $0.qsoid,
                                             message: $0.message) }
    }

    static func insertBody(callsign: String, adif: String) -> Data? {
        struct Body: Encodable {
            var call: String
            var adif: String
        }
        return try? JSONEncoder().encode(Body(call: callsign, adif: adif))
    }

    private func performInsert(_ record: AdifRecord, callsign: String, token: String) async -> TXUploadEvent {
        guard let body = Self.insertBody(callsign: callsign, adif: record.adifText) else {
            return .retryableFailure(record: record, message: "Failed to encode the Clublog request body", retryAfter: nil)
        }
        do {
            let (statusCode, data, retryAfter) = try await post(body, callsign: callsign, token: token)
            let event = Self.event(for: statusCode, body: data, retryAfter: retryAfter, record: record)
            if case .uploaded = event, let warning = Self.parse(data)?.warning, !warning.isEmpty {
                BridgeLog.shared.info("Clublog: warning for \(record.call): \(warning)")
            }
            return event
        } catch {
            return .retryableFailure(record: record, message: error.localizedDescription, retryAfter: nil)
        }
    }

    /// Classifies one HTTP response into an upload event. Static for unit
    /// tests (no network). Unknown 200 statuses are treated as failed — a
    /// success message without a known status is no proof of storage.
    /// 404/409/422 are final per the API rules ("do not send that request
    /// again"); 444 is a connection-closing limit violation — stop, no
    /// retry.
    static func event(for statusCode: Int, body: Data, retryAfter: TimeInterval?,
                      record: AdifRecord) -> TXUploadEvent {
        let parsed = parse(body)
        // Error replies carry their message inside `error.message`.
        let errorMessage = parsed?.error?.message
        // 429 bodies repeat the wait in `error.details.retry_after`.
        let bodyRetryAfter = parsed?.error?.details?.retryAfter.map { TimeInterval($0) }
        switch statusCode {
        case 201:
            // created (a `warning` note surfaces in the log via the caller).
            // The qsoid is retained for delete mirroring (phase 2).
            return .uploaded(record: record, detail: nil, remoteID: parsed?.qsoid.map(String.init))
        case 200:
            switch parsed?.status {
            case "duplicate", "updated":
                // duplicate/updated replies carry the qsoid when the API
                // matched the record — retain what is there.
                return .uploaded(record: record, detail: nil, remoteID: parsed?.qsoid.map(String.init))
            default:
                return .recordFailed(record: record, message: parsed?.message ?? "Unexpected Clublog response")
            }
        case 401, 403:
            return .authHalt(message: errorMessage ?? "HTTP \(statusCode) — token rejected")
        case 404, 409, 422:
            // Final per the API rules: 404 = unknown path/qsoid, 409 =
            // duplicate ADIF upload, 422 = request refused. Retrying
            // would burn the allowance for a request that cannot succeed.
            return .recordFailed(record: record, message: errorMessage ?? "QSO rejected (HTTP \(statusCode))")
        case 429:
            return .retryableFailure(record: record, message: errorMessage ?? "Rate limited by Clublog",
                                     retryAfter: retryAfter ?? bodyRetryAfter)
        case 444:
            // No body: the account is at least twenty times over an
            // allowance. Stop — no retry, no new connection.
            return .banned(message: "Clublog closed the connection (HTTP 444) — limit massively exceeded")
        default:
            return .retryableFailure(record: record, message: errorMessage ?? "HTTP \(statusCode)",
                                     retryAfter: retryAfter ?? bodyRetryAfter)
        }
    }

    private static func parse(_ body: Data) -> ClubLogResponse? {
        try? JSONDecoder().decode(ClubLogResponse.self, from: body)
    }

    // MARK: - Presence check (File-In Compare)

    /// The File-In logbook check: looks the records up in the Clublog log
    /// without uploading. Runs as one batch operation through the shared
    /// queue (waits behind pending uploads/deletes, keeps the pacing
    /// discipline). Read-only — no store is touched, and a failure never
    /// halts the upload queue: the report carries the error instead.
    func checkPresence(_ records: [AdifRecord],
                       progress: @escaping (Int, Int) -> Void) async -> PresenceReport {
        await withCheckedContinuation { continuation in
            queue.enqueueBatch { [weak self] in
                guard let self else {
                    continuation.resume(returning: PresenceReport(error: "Channel is gone"))
                    return .completed
                }
                let report = await self.performPresenceCheck(records, progress: progress)
                continuation.resume(returning: report)
                return .completed
            }
        }
    }

    private func performPresenceCheck(_ records: [AdifRecord],
                                       progress: @escaping (Int, Int) -> Void) async -> PresenceReport {
        var report = PresenceReport()
        // Group by station callsign: the log is picked per record like in
        // the upload path; one station's records share one query series.
        var order: [String] = []
        var groups: [String: [AdifRecord]] = [:]
        for record in records {
            let station = record.rawFields["STATION_CALLSIGN"] ?? ""
            if groups[station] == nil { order.append(station) }
            groups[station, default: []].append(record)
        }
        var done = 0
        progress(0, records.count)
        for station in order {
            guard let group = groups[station] else { continue }
            // Pacing between stations: the queue paces only between
            // operations, and this whole batch is one operation.
            if done > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(ClubLogTX.pacing * 1_000_000_000))
                } catch {
                    BridgeLog.shared.error("Clublog check pacing interrupted: \(error.localizedDescription)")
                }
            }
            switch Self.resolveCall(for: group[0]) {
            case .call(let callsign):
                guard let token = tokenProvider(), !token.isEmpty else {
                    if report.error == nil {
                        report.error = "No Clublog API token — set it in TX → Clublog → Settings"
                    }
                    report.results += group.map { PresenceResult(record: $0, presence: .notVerifiable) }
                    BridgeLog.shared.error("Clublog check: log \(callsign) not checked (no API token).")
                    done += group.count
                    progress(done, records.count)
                    continue
                }
                await classifyGroup(group, callsign: callsign, token: token,
                                    report: &report, progress: progress,
                                    done: &done, total: records.count)
            case .halt(let reason):
                if report.error == nil { report.error = reason }
                report.results += group.map { PresenceResult(record: $0, presence: .notVerifiable) }
                BridgeLog.shared.error("Clublog check: not checked (\(reason)).")
                done += group.count
                progress(done, records.count)
            }
        }
        return report
    }

    /// One station's records through the query endpoint: filter batches of
    /// 100, one request per batch, local exact match per record.
    private func classifyGroup(_ group: [AdifRecord], callsign: String, token: String,
                               report: inout PresenceReport,
                               progress: @escaping (Int, Int) -> Void,
                               done: inout Int, total: Int) async {
        let batches = stride(from: 0, to: group.count,
                             by: ClubLogTX.queryFilterLimit).map {
            Array(group[$0..<min($0 + ClubLogTX.queryFilterLimit, group.count)])
        }
        for batch in batches {
            do {
                try await Task.sleep(nanoseconds: UInt64(ClubLogTX.pacing * 1_000_000_000))
            } catch {
                BridgeLog.shared.error("Clublog check pacing interrupted: \(error.localizedDescription)")
            }
            let built = Self.queryBody(records: batch)
            guard let body = built.data else {
                let reason = built.reason ?? "unknown reason"
                BridgeLog.shared.error("Clublog check: query not built (\(reason)).")
                if report.error == nil {
                    report.error = "Clublog query not built: \(reason)"
                }
                report.results += batch.map { PresenceResult(record: $0, presence: .notVerifiable) }
                done += batch.count
                progress(done, total)
                continue
            }
            do {
                let (statusCode, data, retryAfter) = try await query(body, callsign: callsign, token: token)
                if let failure = Self.queryFailure(statusCode: statusCode, body: data,
                                                    retryAfter: retryAfter) {
                    if report.error == nil { report.error = failure }
                    report.results += batch.map { PresenceResult(record: $0, presence: .notVerifiable) }
                    BridgeLog.shared.error("Clublog check: log \(callsign) not checked (\(failure)).")
                } else if let answers = Self.parseQueryResponse(data, records: batch) {
                    // Live verification (design doc Offener Punkt 7): the
                    // candidate count per filter plus a trimmed raw sample —
                    // filter effectiveness vs. local match failures are
                    // exactly what this phase must separate.
                    let perFilter = zip(batch, answers)
                        .map { "\($0.call)→\($1.candidates.count)" }
                        .joined(separator: ", ")
                    let sample = String(decoding: data.prefix(300), as: UTF8.self)
                    BridgeLog.shared.info(
                        "Clublog check: candidates per filter [\(perFilter)] — sample: \(sample)")
                    report.results += Self.classifyQuery(records: batch, answers: answers)
                    BridgeLog.shared.info(
                        "Clublog check: \(batch.count) QSO(s) in log \(callsign) — " +
                        "\(answers.filter { $0.candidates.count >= ClubLogTX.queryAnswerCap }.count) filter(s) at the answer cap.")
                } else {
                    // Undecodable body: log a trimmed raw sample for the live
                    // verification of the response shape (the OpenAPI
                    // reference is login-gated; the LLM page does not spell
                    // the query response fields out).
                    let sample = String(decoding: data.prefix(400), as: UTF8.self)
                    BridgeLog.shared.error("Clublog check: unrecognized response for log \(callsign) — \(sample)")
                    if report.error == nil {
                        report.error = "Unrecognized Clublog response — see the bridge log"
                    }
                    report.results += batch.map { PresenceResult(record: $0, presence: .notVerifiable) }
                }
            } catch {
                if report.error == nil { report.error = error.localizedDescription }
                report.results += batch.map { PresenceResult(record: $0, presence: .notVerifiable) }
                BridgeLog.shared.error("Clublog check: log \(callsign) not checked (\(error.localizedDescription)).")
            }
            done += batch.count
            progress(done, total)
        }
    }

    /// Query request body: one filter per record — dxcall, band, mode and a
    /// from/to window around the QSO's time (ISO 8601 UTC). Static for unit
    /// tests. Records without a parsable QSO time get no filter — the
    /// caller classifies them not verifiable. Returns the body, or the
    /// reason it could not be built (no parsable QSO time in the batch, or
    /// an encode failure — the caller logs the reason verbatim).
    static func queryBody(records: [AdifRecord]) -> (data: Data?, reason: String?) {
        struct Body: Encodable {
            var filters: [Filter]
        }
        struct Filter: Encodable {
            var dxcall: String
            var band: String
            var mode: String
            var from: String
            var to: String
        }
        var filters: [Filter] = []
        for record in records {
            guard let start = record.qsoDateTime else { continue }
            let from = start.addingTimeInterval(-queryWindow)
            let to = start.addingTimeInterval(queryWindow)
            filters.append(Filter(dxcall: record.call,
                                  band: record.band,
                                  mode: record.mode,
                                  from: Self.isoStamp.string(from: from),
                                  to: Self.isoStamp.string(from: to)))
        }
        guard !filters.isEmpty else {
            return (nil, "no parsable QSO time in the batch (calls: \(records.map(\.call).joined(separator: ", ")))")
        }
        do {
            return (try JSONEncoder().encode(Body(filters: filters)), nil)
        } catch {
            return (nil, "JSON encode failed: \(error.localizedDescription)")
        }
    }

    /// ISO 8601 UTC formatter for the query window ("2026-01-02T14:03:00Z").
    private static let isoStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// One POST to the query endpoint; returns status code, body data and an
    /// optional Retry-After value. Only transport errors throw.
    private func query(_ body: Data, callsign: String, token: String) async throws -> (Int, Data, TimeInterval?) {
        // The callsign goes into the path as it stands — the API explicitly
        // forbids percent-encoding the slash of a portable prefix.
        guard let url = URL(string: "\(ClubLogTX.queryEndpoint)/\(callsign)/qsos/query") else {
            throw ClubLogError.network("Invalid Clublog query URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.userAgent(for: callsign), forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClubLogError.network("No HTTP response from clublog.org")
        }
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        return (http.statusCode, data, retryAfter)
    }

    /// Maps a query response's status code to a user-facing failure; nil
    /// when the body is the answer to classify. Static for unit tests.
    static func queryFailure(statusCode: Int, body: Data, retryAfter: TimeInterval?) -> String? {
        let parsed = parse(body)
        let errorMessage = parsed?.error?.message
        switch statusCode {
        case 200:
            return nil
        case 401, 403:
            return errorMessage ?? "HTTP \(statusCode) — token rejected"
        case 429:
            let bodyRetryAfter = parsed?.error?.details?.retryAfter.map { TimeInterval($0) }
            let wait = Int(retryAfter ?? bodyRetryAfter ?? 60)
            return errorMessage ?? "Rate limited by Clublog — wait \(wait) s"
        case 444:
            return "Clublog closed the connection (HTTP 444) — limit massively exceeded"
        default:
            return errorMessage ?? "HTTP \(statusCode)"
        }
    }

    /// One filter's answer: the QSOs the logbook returned for it.
    struct QueryAnswer: Equatable {
        var candidates: [AdifRecord] = []
        /// True when the answer hit the 100-QSO cap — the view may be
        /// clipped, absence is not proven.
        var capped: Bool = false
    }

    /// Decodes the query response into one answer per filter, in request
    /// order. Returns nil when the shape is not understood (the caller logs
    /// a raw sample for the live verification). Static for unit tests.
    /// Accepted shapes (OpenAPI reference is login-gated; the LLM page
    /// says "each filter returns the matching QSOs and their qsoid values"):
    /// a JSON array of filter results, or an object wrapping that array
    /// under `results`/`filters`.
    static func parseQueryResponse(_ body: Data, records: [AdifRecord]) -> [QueryAnswer]? {
        struct QSO: Decodable {
            var qsoid: Int?
            var dxcall: String?
            var call: String?
            /// Live-verified 26.12.2026: the query answer carries the
            /// contact time under `qsodate` ("2026-12-26T23:31:18Z");
            /// `datetime` stays as a shape fallback.
            var qsodate: String?
            var datetime: String?
            var band: String?
            var mode: String?
        }
        struct FilterResult: Decodable {
            var qsos: [QSO]?
            var results: [QSO]?
        }
        func candidate(_ qso: QSO) -> AdifRecord? {
            guard let call = qso.dxcall ?? qso.call, !call.isEmpty else { return nil }
            let (date, time) = Self.queryDateTimeParts(qso.qsodate ?? qso.datetime)
            var fields: [String: String] = [:]
            if let qsoid = qso.qsoid { fields["APP_CLUBLOG_QSOID"] = String(qsoid) }
            if let band = qso.band { fields["BAND"] = band }
            if let mode = qso.mode { fields["MODE"] = mode }
            return AdifRecord(call: call, qsoDate: date, timeOn: time,
                              band: qso.band ?? "", mode: qso.mode ?? "",
                              rawFields: fields)
        }
        func answers(from filterResults: [FilterResult]) -> [QueryAnswer]? {
            guard filterResults.count == records.count else { return nil }
            return filterResults.map { result in
                let qsos = result.qsos ?? result.results ?? []
                return QueryAnswer(candidates: qsos.compactMap(candidate),
                                   capped: qsos.count >= queryAnswerCap)
            }
        }
        // Shape A: a bare JSON array of filter results.
        if let array = try? JSONDecoder().decode([FilterResult].self, from: body) {
            return answers(from: array)
        }
        // Shape B: an object wrapping the array.
        struct Wrapper: Decodable {
            var results: [FilterResult]?
            var filters: [FilterResult]?
        }
        if let wrapper = try? JSONDecoder().decode(Wrapper.self, from: body),
           let array = wrapper.results ?? wrapper.filters {
            return answers(from: array)
        }
        return nil
    }

    /// Splits a query datetime ("2026-01-02T14:03:00Z" or "2026-01-02
    /// 14:03:00") into ADIF-style date (yyyyMMdd) and time (HHmmss).
    private static func queryDateTimeParts(_ datetime: String?) -> (String, String) {
        guard let datetime, datetime.count >= 19 else { return ("", "") }
        let digits = datetime.compactMap { $0.isNumber ? $0 : nil }
        guard digits.count >= 14 else { return ("", "") }
        let date = digits.prefix(8).map(String.init).joined()
        let time = digits.dropFirst(8).prefix(6).map(String.init).joined()
        return (date, time)
    }

    /// Classifies one filter batch: present when a candidate matches the
    /// record exactly (base call, UTC day, time within tolerance, band and
    /// mode); a capped answer proves nothing — not verifiable. Static for
    /// unit tests.
    static func classifyQuery(records: [AdifRecord], answers: [QueryAnswer]) -> [PresenceResult] {
        zip(records, answers).map { record, answer in
            if answer.capped {
                return PresenceResult(record: record, presence: .notVerifiable)
            }
            let present = answer.candidates.contains { candidate in
                Self.baseCall(candidate.call) == Self.baseCall(record.call)
                    && (candidate.qsoDate.isEmpty || candidate.qsoDate == record.qsoDate)
                    && (candidate.band.isEmpty || Self.bandsMatch(candidate.band, record.band))
                    && (candidate.mode.isEmpty
                        || candidate.mode.caseInsensitiveCompare(record.mode) == .orderedSame)
                    && Self.timeMatches(candidate.timeOn, record.timeOn)
            }
            return PresenceResult(record: record, presence: present ? .present : .missing)
        }
    }

    /// Band comparison tolerant to the query answer's meter-number shape:
    /// Clublog returns "40" where ADIF writes "40m" (live-verified
    /// 26.12.2026). Strips a trailing "m" from both sides when the
    /// remainder is all digits ("70cm" passes through — no false match
    /// against a plain "70"). Internal for unit tests.
    static func bandsMatch(_ a: String, _ b: String) -> Bool {
        if a.caseInsensitiveCompare(b) == .orderedSame { return true }
        return Self.meterNumber(a) == Self.meterNumber(b)
    }

    private static func meterNumber(_ band: String) -> String {
        let lower = band.lowercased()
        guard lower.hasSuffix("m") else { return lower }
        let prefix = lower.dropLast()
        guard !prefix.isEmpty, prefix.allSatisfy(\.isNumber) else { return lower }
        return String(prefix)
    }

    /// Contact-time match within the tolerance, tolerating "HHmm" vs
    /// "HHmmss" formatting (same rule as the QRZ presence check).
    private static func timeMatches(_ a: String, _ b: String) -> Bool {
        guard let aSeconds = AdifRecord.timeSeconds(a),
              let bSeconds = AdifRecord.timeSeconds(b) else { return false }
        return abs(aSeconds - bSeconds) <= Int(timeMatchTolerance)
    }

    /// Base call without the prefix segment ("F/HB9HID" → "HB9HID") — same
    /// rule as the QRZ presence check.
    private static func baseCall(_ call: String) -> String {
        guard let slash = call.uppercased().firstIndex(of: "/") else {
            return call.uppercased()
        }
        let suffix = call[call.index(after: slash)...]
        return suffix.isEmpty ? call.uppercased() : String(suffix).uppercased()
    }

    // MARK: - Transport

    /// One POST to the Clublog REST API; returns status code, body data and
    /// an optional Retry-After value. Only transport errors throw — status
    /// classification happens in `event(for:...)`. The user agent is set
    /// per request (it carries the log's callsign — see `userAgent(for:)`).
    private func post(_ body: Data, callsign: String, token: String) async throws -> (Int, Data, TimeInterval?) {
        guard let url = URL(string: ClubLogTX.endpoint) else {
            throw ClubLogError.network("Invalid Clublog API endpoint URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.userAgent(for: callsign), forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClubLogError.network("No HTTP response from clublog.org")
        }
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        return (http.statusCode, data, retryAfter)
    }

    /// One DELETE to the Clublog REST API (`/qso/{qsoid}`); returns status
    /// code, body data and an optional Retry-After value. Only transport
    /// errors throw — status classification happens in
    /// `deleteEvent(for:...)`.
    private func delete(qsoid: Int, callsign: String, token: String) async throws -> (Int, Data, TimeInterval?) {
        guard let url = URL(string: "\(ClubLogTX.endpoint)/\(qsoid)") else {
            throw ClubLogError.network("Invalid Clublog delete URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.userAgent(for: callsign), forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClubLogError.network("No HTTP response from clublog.org")
        }
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        return (http.statusCode, data, retryAfter)
    }
}

/// Clublog transport errors (classification of HTTP statuses lives in
/// `ClubLogTX.event(for:...)`).
enum ClubLogError: Error {
    case network(String)
}
