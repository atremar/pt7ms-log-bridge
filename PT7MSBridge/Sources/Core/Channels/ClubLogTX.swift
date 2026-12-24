import Foundation

/// TX channel for the Club Log REST API v1 (fan-out route). Phase 2
/// (23.12.2026) adds delete mirroring: every upload retains the qsoid
/// the API returns (`remoteID`), deletions remove the QSO via
/// `DELETE /qso/{qsoid}`. Uploads run strictly sequentially, one
/// `POST /api/v1/qso` per QSO, paced above one per second so the
/// account's 60-requests-per-minute allowance is never tripped (a batch
/// endpoint exists if backlogs ever need it). Auth is a single bearer
/// token (`cl_…`, Club Log → Settings → API) serving every callsign on
/// the account; the log is picked per record via STATION_CALLSIGN. The
/// legacy realtime.php/putlogs.php APIs are closed to new projects and
/// are not used. Request building and response classification live
/// here; sequencing (queue, pacing, gates) lives in the shared
/// SequencedTXQueue (design doc "Gemeinsame Cloud-TX-Bausteine").
@MainActor
final class ClubLogTX: CloudTXChannel, DeleteMirroringTX {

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
            return .halt("Record for \(record.call) has no STATION_CALLSIGN — no Club Log log selectable")
        }
        return .call(callsign)
    }

    private static let endpoint = "https://clublog.org/api/v1/qso"
    /// Bundle version for the user agent; falls back to 1.0 outside a
    /// bundled app (e.g. unit tests).
    private static let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    /// >1 s keeps the account's 60-requests-per-minute allowance untripped.
    private static let pacing: TimeInterval = 1.2

    /// Identifiable user agent (Club Log bans generic or spoofed agents).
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
        queue.enqueue(records: records, gate: shouldUpload) { [weak self] record in
            await self?.upload(record) ?? .skipped
        }
    }

    /// Drops queued work (settings change, auth halt). Store states are
    /// untouched — pending records stay pending and can be re-offered later.
    func reset() {
        queue.reset()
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
            return .halted("No Club Log API token — set it in TX → clublog → Settings")
        }
        guard let qsoid = remoteIDProvider?(record).flatMap(Int.init) else {
            return .performed(.deleteFailed(
                record: record,
                message: "No qsoid retained (uploaded before phase 2) — re-save the QSO in the source logger to re-upload it, then delete again"))
        }
        BridgeLog.shared.info("Club Log: deleting \(record.call) (\(record.band) \(record.mode)) as \(callsign), qsoid \(qsoid).")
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
                                 message: parsed?.message ?? errorMessage ?? "Unexpected Club Log response")
        case 404:
            BridgeLog.shared.info("Club Log: delete for \(record.call) — qsoid already absent (idempotent success).")
            return .deleted(record: record)
        case 401, 403:
            return .authHalt(message: errorMessage ?? "HTTP \(statusCode) — token rejected")
        case 429:
            return .deleteRetryable(record: record, message: errorMessage ?? "Rate limited by Club Log",
                                    retryAfter: retryAfter ?? bodyRetryAfter)
        case 444:
            // No body: the account is at least twenty times over an
            // allowance. Stop — no retry, no new connection.
            return .banned(message: "Club Log closed the connection (HTTP 444) — limit massively exceeded")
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
            return .halted("No Club Log API token — set it in TX → clublog → Settings")
        }
        BridgeLog.shared.info("Club Log: uploading \(record.call) (\(record.band) \(record.mode)) as \(callsign).")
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
    static func insertBody(callsign: String, adif: String) -> Data? {
        struct Body: Encodable {
            var call: String
            var adif: String
        }
        return try? JSONEncoder().encode(Body(call: callsign, adif: adif))
    }

    private func performInsert(_ record: AdifRecord, callsign: String, token: String) async -> TXUploadEvent {
        guard let body = Self.insertBody(callsign: callsign, adif: record.adifText) else {
            return .retryableFailure(record: record, message: "Failed to encode the Club Log request body", retryAfter: nil)
        }
        do {
            let (statusCode, data, retryAfter) = try await post(body, callsign: callsign, token: token)
            let event = Self.event(for: statusCode, body: data, retryAfter: retryAfter, record: record)
            if case .uploaded = event, let warning = Self.parse(data)?.warning, !warning.isEmpty {
                BridgeLog.shared.info("Club Log: warning for \(record.call): \(warning)")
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
                return .recordFailed(record: record, message: parsed?.message ?? "Unexpected Club Log response")
            }
        case 401, 403:
            return .authHalt(message: errorMessage ?? "HTTP \(statusCode) — token rejected")
        case 404, 409, 422:
            // Final per the API rules: 404 = unknown path/qsoid, 409 =
            // duplicate ADIF upload, 422 = request refused. Retrying
            // would burn the allowance for a request that cannot succeed.
            return .recordFailed(record: record, message: errorMessage ?? "QSO rejected (HTTP \(statusCode))")
        case 429:
            return .retryableFailure(record: record, message: errorMessage ?? "Rate limited by Club Log",
                                     retryAfter: retryAfter ?? bodyRetryAfter)
        case 444:
            // No body: the account is at least twenty times over an
            // allowance. Stop — no retry, no new connection.
            return .banned(message: "Club Log closed the connection (HTTP 444) — limit massively exceeded")
        default:
            return .retryableFailure(record: record, message: errorMessage ?? "HTTP \(statusCode)",
                                     retryAfter: retryAfter ?? bodyRetryAfter)
        }
    }

    private static func parse(_ body: Data) -> ClubLogResponse? {
        try? JSONDecoder().decode(ClubLogResponse.self, from: body)
    }

    // MARK: - Transport

    /// One POST to the Club Log REST API; returns status code, body data and
    /// an optional Retry-After value. Only transport errors throw — status
    /// classification happens in `event(for:...)`. The user agent is set
    /// per request (it carries the log's callsign — see `userAgent(for:)`).
    private func post(_ body: Data, callsign: String, token: String) async throws -> (Int, Data, TimeInterval?) {
        guard let url = URL(string: ClubLogTX.endpoint) else {
            throw ClubLogError.network("Invalid Club Log API endpoint URL")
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

    /// One DELETE to the Club Log REST API (`/qso/{qsoid}`); returns status
    /// code, body data and an optional Retry-After value. Only transport
    /// errors throw — status classification happens in
    /// `deleteEvent(for:...)`.
    private func delete(qsoid: Int, callsign: String, token: String) async throws -> (Int, Data, TimeInterval?) {
        guard let url = URL(string: "\(ClubLogTX.endpoint)/\(qsoid)") else {
            throw ClubLogError.network("Invalid Club Log delete URL")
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

/// Club Log transport errors (classification of HTTP statuses lives in
/// `ClubLogTX.event(for:...)`).
enum ClubLogError: Error {
    case network(String)
}
