import Foundation

/// QRZ Logbook API errors, classified for the engine's retry policy.
enum QrzUploadError: Error {
    case auth(String)
    case rateLimited(retryAfter: TimeInterval?)
    case server(String)
    case network(String)
    case rejected(String)
}

/// TX channel for the qrz.com logbook (fan-out route). Uploads run strictly
/// sequentially — one HTTP request per QSO, paced at about one per second —
/// so contest-sized batches never hammer the API (the failure mode of the old
/// QSO Upload Utility). Deletes resolve the target record per QSO via FETCH
/// (call + exact UTC day) and remove it by its transient LOGID. Request
/// building and response classification live here (plus
/// `QrzResponseParser`); sequencing (queue, pacing, gates) lives in the
/// shared SequencedTXQueue (design doc "Gemeinsame Cloud-TX-Bausteine").
@MainActor
final class QrzLogbookTX: CloudTXChannel, DeleteMirroringTX, PresenceCheckingTX {

    let id = "qrz"

    /// Called for every operation outcome; the engine wires this to its
    /// store.
    var onEvent: ((TXUploadEvent) -> Void)? {
        get { queue.onEvent }
        set { queue.onEvent = newValue }
    }
    /// Engine hook: records whose store state changed while queued are
    /// skipped instead of uploaded twice.
    var shouldUpload: ((AdifRecord) -> Bool)?
    /// Resolves the API key for one callsign (KeychainStore folds both
    /// sides to uppercase). Injectable so unit tests never touch the
    /// real Keychain.
    var apiKeyProvider: (String) -> String? = { KeychainStore.loadQRZAPIKey(for: $0) }
    /// Protocol property, unused by QRZ: deletes resolve their records
    /// via FETCH at delete time (no LOGID persistence — design doc
    /// decision); ID-retaining channels (Club Log) consult it.
    var remoteIDProvider: ((AdifRecord) -> String?)?

    private static let endpoint = "https://logbook.qrz.com/api"
    /// Bundle version for the user agent; falls back to 1.0 outside a
    /// bundled app (e.g. unit tests).
    private static let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    /// QRZ requires an identifiable user agent; generic agents may be
    /// rate-limited (API developer guide). For widely distributed
    /// applications the documented format is ApplicationName/<version>
    /// without a callsign — the callsign form is for personal scripts
    /// (Club Log, in contrast, requires the operator's callsign).
    private static let userAgent = "PT7MSBridge/\(appVersion)"
    private static let pacing: TimeInterval = 1.0
    /// Contact-time tolerance for the FETCH exact match (seconds).
    private static let timeMatchTolerance = 90

    private let session: URLSession
    private let queue = SequencedTXQueue(pacing: QrzLogbookTX.pacing)

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.httpAdditionalHeaders = ["User-Agent": QrzLogbookTX.userAgent]
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - TXChannel

    func send(_ records: [AdifRecord]) throws {
        queue.enqueue(records: records, gate: shouldUpload) { [weak self] record in
            await self?.insertStep(record) ?? .skipped
        }
    }

    /// Queues delete operations (FETCH → DELETE LOGIDS per record). Deletes
    /// bypass the pending-upload gate: the record is being removed, not
    /// uploaded.
    func sendDeletes(_ records: [AdifRecord]) throws {
        queue.enqueue(records: records, gate: nil) { [weak self] record in
            await self?.deleteStep(record) ?? .skipped
        }
    }

    /// Removes queued (not yet started) delete operations for the given
    /// record keys. An edit's replacement supersedes the preceding delete —
    /// the replacement INSERT updates the qrz.com entry in place. Gated
    /// operations with those keys are dropped too; the drain-time gate
    /// would filter them anyway. Returns the number of cancelled operations.
    @discardableResult
    func cancelDeletes(keys: Set<String>) -> Int {
        queue.cancelOperations(matching: keys)
    }

    /// Drops queued work (settings change, auth halt). Store states are
    /// untouched — pending records stay pending and can be re-offered later.
    func reset() {
        queue.reset()
    }

    // MARK: - Steps

    /// One insert through key selection and the POST.
    /// Key selection is per record: the callsign the QSO was logged with
    /// (STATION_CALLSIGN, from the N1MM <mycall> element) picks its own
    /// logbook key. A missing callsign or a callsign without a stored key
    /// halts the queue like an auth problem — records stay pending and the
    /// engine re-offers them after the next settings change (i.e. once the
    /// user has stored the key). Marking them failed instead would trap
    /// them: failed records are not re-offered automatically.
    private func insertStep(_ record: AdifRecord) async -> SequencedTXQueue.Step {
        let resolution = Self.resolveKey(for: record, provider: apiKeyProvider)
        guard case .key(let apiKey) = resolution else {
            if case .halt(let message) = resolution {
                return .halted(message)
            }
            return .skipped
        }
        BridgeLog.shared.info("QRZ: uploading \(record.call) (\(record.band) \(record.mode)) as \(record.rawFields["STATION_CALLSIGN"] ?? "?").")
        return .performed(await performInsert(record, apiKey: apiKey))
    }

    /// One delete through key selection and the FETCH → DELETE flow.
    private func deleteStep(_ record: AdifRecord) async -> SequencedTXQueue.Step {
        let resolution = Self.resolveKey(for: record, provider: apiKeyProvider)
        guard case .key(let apiKey) = resolution else {
            if case .halt(let message) = resolution {
                return .halted(message)
            }
            return .skipped
        }
        return .performed(await performDelete(record, apiKey: apiKey))
    }

    // MARK: - Key selection

    /// Outcome of per-record key selection: the key to use, or the reason
    /// the queue must halt (user-facing message).
    enum KeyResolution: Equatable {
        case key(String)
        case halt(String)
    }

    /// Key selection for one record: the QSO's STATION_CALLSIGN (from the
    /// N1MM `<mycall>` element) picks its own logbook key. A halt reason
    /// stops the queue like an auth problem. Static and provider-injected
    /// for unit tests (no Keychain, no network).
    static func resolveKey(for record: AdifRecord,
                           provider: (String) -> String?) -> KeyResolution {
        guard let callsign = record.rawFields["STATION_CALLSIGN"],
              !callsign.isEmpty else {
            return .halt("Record for \(record.call) has no STATION_CALLSIGN — no API key mapping possible")
        }
        guard let key = provider(callsign),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .halt("No qrz.com API key for STATION_CALLSIGN \(callsign)")
        }
        return .key(key.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Insert

    private func performInsert(_ record: AdifRecord, apiKey: String) async -> TXUploadEvent {
        do {
            let body = QrzResponseParser.insertRequestBody(apiKey: apiKey, adif: record.adifText)
            let parsed = QrzResponseParser.parse(try await post(body))
            return Self.insertEvent(for: parsed, record: record)
        } catch let error as QrzUploadError {
            return Self.event(for: error, record: record)
        } catch {
            return .retryableFailure(record: record, message: error.localizedDescription, retryAfter: nil)
        }
    }

    /// Pure classification of an INSERT response (static + injected record
    /// so the FAIL branching is unit-testable without network — the same
    /// pattern as ClubLogTX's response mapper). Duplicates upload
    /// idempotently; a server-side internal error keeps the record pending
    /// (retryable — the engine's backoff applies); every other FAIL/PARTIAL
    /// is a verdict on the record and fails it terminally.
    static func insertEvent(for parsed: QrzResponse, record: AdifRecord) -> TXUploadEvent {
        switch parsed.result {
        case .ok:
            return .uploaded(record: record, detail: nil, remoteID: nil)
        case .replace:
            return .uploaded(record: record, detail: "replaced an existing record", remoteID: nil)
        case .auth:
            return .authHalt(message: parsed.reason ?? "RESULT=AUTH")
        case .fail:
            if QrzResponseParser.isDuplicateReason(parsed.reason) {
                return .uploaded(record: record, detail: "replaced an existing record", remoteID: nil)
            }
            if QrzResponseParser.isInternalErrorReason(parsed.reason) {
                return .retryableFailure(record: record,
                                         message: parsed.reason ?? "internal error",
                                         retryAfter: nil)
            }
            return .recordFailed(record: record, message: parsed.reason ?? "unspecified FAIL")
        case .partial:
            return .recordFailed(record: record, message: "Unexpected RESULT=PARTIAL for INSERT")
        case .unknown(let raw):
            return .recordFailed(record: record, message: "Unknown RESULT=\(raw)")
        }
    }

    private static func event(for error: QrzUploadError, record: AdifRecord) -> TXUploadEvent {
        switch error {
        case .auth(let message):
            return .authHalt(message: message)
        case .rateLimited(let retryAfter):
            return .retryableFailure(record: record, message: "Rate limited by qrz.com", retryAfter: retryAfter)
        case .server(let message):
            return .retryableFailure(record: record, message: message, retryAfter: nil)
        case .network(let message):
            return .retryableFailure(record: record, message: message, retryAfter: nil)
        case .rejected(let message):
            return .recordFailed(record: record, message: message)
        }
    }

    // MARK: - Delete

    /// FETCH (call + exact UTC day) with AFTERLOGID paging (QRZ-documented:
    /// MAX 250 per page, cursor = highest logid + 1, until a short page) →
    /// client-side exact match → DELETE by the transient LOGIDs. LOGIDs are
    /// never persisted. Paging makes the view provably complete, so "no
    /// match" is a verified absence (C-06).
    private func performDelete(_ record: AdifRecord, apiKey: String) async -> TXUploadEvent {
        do {
            BridgeLog.shared.info("QRZ: deleting \(record.call) (\(record.qsoDate) \(record.timeOn)).")
            var candidates: [AdifRecord] = []
            var rawRecordCount = 0
            var reportedCount: Int?
            var pages = 0
            var afterLogID = 0
            while true {
                let fetchRaw = try await post(
                    QrzResponseParser.fetchRequestBody(
                        apiKey: apiKey, call: record.call, qsoDate: record.qsoDate,
                        afterLogID: afterLogID)
                )
                let fetched = QrzResponseParser.parse(fetchRaw)
                switch fetched.result {
                case .ok, .partial:
                    break
                case .auth:
                    throw QrzUploadError.auth(fetched.reason ?? "RESULT=AUTH")
                case .fail, .replace, .unknown:
                    if fetched.result == .fail, fetched.count == 0, fetched.reason == nil {
                        // The same qrz quirk as the dry-run FETCH: a filter
                        // matching nothing answers FAIL&COUNT=0 — the record
                        // is genuinely absent, the delete is idempotent
                        // success (design doc "nothing to delete").
                        BridgeLog.shared.info(
                            "QRZ: FETCH matched nothing (RESULT=FAIL&COUNT=0) — empty view.")
                    } else {
                        BridgeLog.shared.error(
                            "QRZ: FETCH rejected — raw: \(fetchRaw.prefix(300))")
                        throw QrzUploadError.rejected(fetched.reason ?? "FETCH failed")
                    }
                }
                let pageRaw = fetched.adif.map { AdifFormatParser.rawRecordFields(in: $0) } ?? []
                // The FETCH ADIF omits fields a real log record needs (band,
                // sometimes QSO_DATE/MODE) — the strict parser would drop it.
                candidates += pageRaw.compactMap(Self.fetchCandidate)
                rawRecordCount += pageRaw.count
                reportedCount = fetched.count
                pages += 1
                // A short page ends the paging: the view is complete.
                guard pageRaw.count >= QrzResponseParser.fetchMaxResults else { break }
                // Cursor: the highest logid of this page plus one
                // (QRZ-documented paging).
                guard let cursor = Self.nextFetchCursor(pageRaw) else { break }
                afterLogID = cursor
                // Defensive cap against endless loops: 20 pages = 5000
                // records with one call on one day, far beyond any real log.
                if pages >= 20 {
                    BridgeLog.shared.error(
                        "QRZ: FETCH paging for \(record.call) hit the 20-page cap; view may be incomplete.")
                    break
                }
            }
            let truncated = Self.isFetchViewTruncated(
                collectedRawCount: rawRecordCount, reportedCount: reportedCount)
            let matched = candidates.filter { Self.matches($0, record) }
            let detail = candidates.map {
                "\($0.call) \($0.qsoDate) \($0.timeOn) logid=\($0.rawFields["APP_QRZLOG_LOGID"] ?? "?")"
            }.joined(separator: "; ")
            BridgeLog.shared.info(
                "QRZ FETCH for \(record.call): COUNT=\(reportedCount ?? -1), pages \(pages), " +
                "parsed \(candidates.count), matched \(matched.count) [\(detail)].")
            let logids = matched.compactMap { $0.rawFields["APP_QRZLOG_LOGID"] }
            guard !logids.isEmpty else {
                // No match in a provably complete view: the record is
                // genuinely absent — idempotent success. An incomplete view
                // (paging cap or COUNT mismatch) proves nothing: the record
                // may exist beyond the collected pages (C-06), so absence
                // stays unverified and the status stays.
                if truncated {
                    BridgeLog.shared.error(
                        "QRZ: FETCH view for \(record.call) incomplete " +
                        "(collected \(rawRecordCount), COUNT=\(reportedCount ?? -1)); " +
                        "cannot verify absence — delete unverified, keeping status.")
                    return .deleteFailed(record: record, message: "FETCH view incomplete; record possibly beyond the collected pages")
                }
                BridgeLog.shared.info("QRZ: no matching record for \(record.call) on \(record.qsoDate); nothing to delete.")
                return .deleted(record: record)
            }
            if truncated {
                // The matched records are deleted by their server-confirmed
                // LOGIDs, but a duplicate could exist beyond the collected pages.
                BridgeLog.shared.info(
                    "QRZ: FETCH view for \(record.call) incomplete " +
                    "(collected \(rawRecordCount), COUNT=\(reportedCount ?? -1)); " +
                    "verify on qrz.com that no duplicate remains.")
            }

            let deleted = QrzResponseParser.parse(try await post(
                QrzResponseParser.deleteRequestBody(apiKey: apiKey, logids: logids)
            ))
            switch deleted.result {
            case .ok, .partial:
                // PARTIAL: some logids were already gone; what was found is removed.
                return .deleted(record: record)
            case .fail:
                // Documented as "none of the requested logids were found" —
                // the record is already absent, which is the goal.
                BridgeLog.shared.info("QRZ: delete for \(record.call) matched nothing (\(deleted.reason ?? "no reason")).")
                return .deleted(record: record)
            case .auth:
                throw QrzUploadError.auth(deleted.reason ?? "RESULT=AUTH")
            case .replace, .unknown:
                throw QrzUploadError.server("Unexpected DELETE result\(deleted.reason.map { ": \($0)" } ?? "")")
            }
        } catch let error as QrzUploadError {
            switch error {
            case .auth(let message):
                return .authHalt(message: message)
            case .rateLimited(let retryAfter):
                return .deleteRetryable(record: record, message: "Rate limited by qrz.com", retryAfter: retryAfter)
            case .server(let message), .network(let message):
                return .deleteRetryable(record: record, message: message, retryAfter: nil)
            case .rejected(let message):
                return .deleteFailed(record: record, message: message)
            }
        } catch {
            return .deleteRetryable(record: record, message: error.localizedDescription, retryAfter: nil)
        }
    }

    /// Paging cursor for FETCH: the highest APP_QRZLOG_LOGID of a page plus
    /// one (QRZ-documented). Nil when the page carries no LOGIDs — nothing
    /// more to page through. Internal for unit tests.
    static func nextFetchCursor(_ rawFieldsList: [[String: String]]) -> Int? {
        rawFieldsList
            .compactMap { Int($0["APP_QRZLOG_LOGID"] ?? "") }
            .max()
            .map { $0 + 1 }
    }

    /// True when the paged FETCH view is still incomplete: the server
    /// reported more records than were collected across all pages (paging
    /// failed or hit the page cap). Replaces the pre-paging truncation
    /// guard (C-06): the page limit itself is now the loop condition — this
    /// check only catches a COUNT mismatch over the collected view.
    /// Internal for unit tests.
    static func isFetchViewTruncated(collectedRawCount: Int, reportedCount: Int?) -> Bool {
        (reportedCount ?? collectedRawCount) > collectedRawCount
    }

    /// Lenient FETCH candidate: only CALL and the transient LOGID are
    /// required; missing band/date/time simply make the exact match below
    /// weaker, not the record unusable. Internal for unit tests.
    static func fetchCandidate(_ fields: [String: String]) -> AdifRecord? {
        guard let call = fields["CALL"], !call.isEmpty,
              let logid = fields["APP_QRZLOG_LOGID"], !logid.isEmpty else { return nil }
        var fields = fields
        var band = fields["BAND"] ?? ""
        if band.isEmpty, let freqText = fields["FREQ"],
           let freqMHz = Double(freqText) {
            band = AdifFormatParser.band(forFrequencyMHz: freqMHz)
        }
        fields["BAND"] = band
        return AdifRecord(call: call,
                          qsoDate: fields["QSO_DATE"] ?? "",
                          timeOn: fields["TIME_ON"] ?? "",
                          band: band,
                          mode: fields["MODE"] ?? "",
                          rawFields: fields)
    }

    /// Exact-match helper for FETCH results: same call, UTC day when the
    /// candidate carries one, contact time within a small tolerance
    /// (TIME_ON formatting may differ between loggers, "HHmm" vs "HHmmss").
    /// Calls are compared without their prefix segment: qrz.com stores
    /// "F/HB9HID" as "HB9HID". Internal for unit tests.
    static func matches(_ candidate: AdifRecord, _ target: AdifRecord) -> Bool {
        guard Self.baseCall(candidate.call) == Self.baseCall(target.call),
              candidate.qsoDate.isEmpty || candidate.qsoDate == target.qsoDate,
              let candidateTime = candidate.timeOnSeconds,
              let targetTime = target.timeOnSeconds else { return false }
        return abs(candidateTime - targetTime) <= QrzLogbookTX.timeMatchTolerance
    }

    /// Drops the prefix segment of prefixed/ported calls ("F/HB9HID" →
    /// "HB9HID"); plain calls pass through unchanged. Internal for unit tests.
    static func baseCall(_ call: String) -> String {
        guard let slash = call.uppercased().firstIndex(of: "/") else {
            return call.uppercased()
        }
        let suffix = call[call.index(after: slash)...]
        return suffix.isEmpty ? call.uppercased() : String(suffix).uppercased()
    }

    // MARK: - Presence check (File-In dry run)

    /// The File-In dry run: looks the records up in the logbook without
    /// uploading. One FETCH per distinct station/day group (BETWEEN pins
    /// the day, no callsign filter — one request serves every QSO of the
    /// day), the local exact match classifies each record. Runs as one
    /// batch operation through the shared queue: it waits behind pending
    /// uploads/deletes and keeps the pacing discipline. Read-only — no
    /// store is touched, and a failure never halts the upload queue:
    /// the report carries the error instead.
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
        let groups = Self.groupByStationDay(records)
        var done = 0
        progress(0, records.count)
        for group in groups {
            guard let representative = group.records.first else { continue }
            // Pacing between groups: the queue paces only between
            // operations, and this whole batch is one operation.
            if done > 0 {
                do {
                    try await Task.sleep(nanoseconds: UInt64(QrzLogbookTX.pacing * 1_000_000_000))
                } catch {
                    BridgeLog.shared.error("QRZ dry run pacing interrupted: \(error.localizedDescription)")
                }
            }
            // Key selection per group: the station callsign picks its own
            // logbook (the same rule the upload path applies per record).
            switch Self.resolveKey(for: representative, provider: apiKeyProvider) {
            case .key(let apiKey):
                do {
                    let view = try await fetchDayView(apiKey: apiKey, day: group.day)
                    report.results += Self.classify(records: group.records,
                                                    candidates: view.candidates,
                                                    truncated: view.truncated)
                    BridgeLog.shared.info(
                        "QRZ dry run: \(group.records.count) QSO(s) on \(group.day) — " +
                        "\(view.candidates.count) logbook record(s) fetched" +
                        (view.truncated ? ", view incomplete." : "."))
                } catch {
                    let message: String
                    if let qrzError = error as? QrzUploadError {
                        switch qrzError {
                        case .auth(let text): message = text
                        case .rateLimited: message = "Rate limited by qrz.com"
                        case .server(let text), .network(let text), .rejected(let text): message = text
                        }
                    } else {
                        message = error.localizedDescription
                    }
                    if report.error == nil { report.error = message }
                    report.results += group.records.map {
                        PresenceResult(record: $0, presence: .notVerifiable)
                    }
                    BridgeLog.shared.error("QRZ dry run: \(group.day) not checked (\(message)).")
                }
            case .halt(let reason):
                if report.error == nil { report.error = reason }
                report.results += group.records.map {
                    PresenceResult(record: $0, presence: .notVerifiable)
                }
                BridgeLog.shared.error("QRZ dry run: \(group.day) not checked (\(reason)).")
            }
            done += group.records.count
            progress(done, records.count)
        }
        return report
    }

    /// One day's complete FETCH view (paging included). Throws on
    /// request/response failure; the caller classifies.
    private func fetchDayView(apiKey: String, day: String) async throws
        -> (candidates: [AdifRecord], truncated: Bool) {
        var candidates: [AdifRecord] = []
        var rawRecordCount = 0
        var reportedCount: Int?
        var pages = 0
        var afterLogID = 0
        while true {
            let fetchRaw = try await post(
                QrzResponseParser.fetchDayRequestBody(apiKey: apiKey, day: day,
                                                      afterLogID: afterLogID)
            )
            let fetched = QrzResponseParser.parse(fetchRaw)
            switch fetched.result {
            case .ok, .partial:
                break
            case .auth:
                throw QrzUploadError.auth(fetched.reason ?? "RESULT=AUTH")
            case .fail, .replace, .unknown:
                if fetched.result == .fail, fetched.count == 0, fetched.reason == nil {
                    // qrz quirk (live-verified 26.12.2026): a filter that
                    // matches nothing answers RESULT=FAIL&COUNT=0 without a
                    // reason — an empty view, not an error (an empty day
                    // after a mass delete must classify as missing, not
                    // block the check). The empty page ends the loop below.
                    BridgeLog.shared.info(
                        "QRZ: FETCH matched nothing (RESULT=FAIL&COUNT=0) — empty view.")
                } else {
                    BridgeLog.shared.error(
                        "QRZ: FETCH rejected — raw: \(fetchRaw.prefix(300))")
                    throw QrzUploadError.rejected(fetched.reason ?? "FETCH failed")
                }
            }
            let pageRaw = fetched.adif.map { AdifFormatParser.rawRecordFields(in: $0) } ?? []
            candidates += pageRaw.compactMap(Self.fetchCandidate)
            rawRecordCount += pageRaw.count
            reportedCount = fetched.count
            pages += 1
            // A short page ends the paging: the view is complete.
            guard pageRaw.count >= QrzResponseParser.fetchMaxResults else { break }
            guard let cursor = Self.nextFetchCursor(pageRaw) else { break }
            afterLogID = cursor
            // Defensive cap against endless loops: 20 pages = 5000
            // records on one day, far beyond any real log day.
            if pages >= 20 {
                BridgeLog.shared.error(
                    "QRZ: FETCH paging for \(day) hit the 20-page cap; view may be incomplete.")
                break
            }
        }
        let truncated = Self.isFetchViewTruncated(
            collectedRawCount: rawRecordCount, reportedCount: reportedCount)
        return (candidates, truncated)
    }

    /// Groups records by station callsign and UTC day, first-seen order —
    /// the dry run FETCHes one station-day at a time (one request serves
    /// every QSO of the day; the station callsign picks the logbook).
    /// Internal for unit tests.
    static func groupByStationDay(_ records: [AdifRecord])
        -> [(station: String, day: String, records: [AdifRecord])] {
        struct Group {
            let station: String
            let day: String
            var records: [AdifRecord] = []
        }
        var order: [String] = []
        var groups: [String: Group] = [:]
        for record in records {
            let station = record.rawFields["STATION_CALLSIGN"] ?? ""
            let key = "\(station)|\(record.qsoDate)"
            if groups[key] == nil {
                order.append(key)
                groups[key] = Group(station: station, day: record.qsoDate)
            }
            groups[key]?.records.append(record)
        }
        return order.compactMap { key in
            groups[key].map { ($0.station, $0.day, $0.records) }
        }
    }

    /// Classifies one group's records against the fetched candidates: the
    /// same exact match as the delete path (call without prefix, UTC day,
    /// contact time within tolerance). A truncated FETCH view proves
    /// nothing — every record of the group stays unverified. Internal
    /// for unit tests.
    static func classify(records: [AdifRecord], candidates: [AdifRecord],
                         truncated: Bool) -> [PresenceResult] {
        if truncated {
            return records.map { PresenceResult(record: $0, presence: .notVerifiable) }
        }
        return records.map { record in
            PresenceResult(record: record,
                           presence: candidates.contains { matches($0, record) } ? .present : .missing)
        }
    }

    // MARK: - Transport

    /// One POST to the QRZ API with status-code classification; returns the
    /// response body for parsing.
    private func post(_ body: String) async throws -> String {
        guard let url = URL(string: QrzLogbookTX.endpoint) else {
            throw QrzUploadError.network("Invalid QRZ API endpoint URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QrzUploadError.network("No HTTP response from qrz.com")
        }
        switch http.statusCode {
        case 200...299:
            break
        case 401:
            throw QrzUploadError.auth("HTTP 401")
        case 403:
            // Ambiguous at the HTTP level: an auth rejection OR a
            // payload-triggered block (WAF — a call containing
            // "<script>" produced exactly this, TC1 29.12.2026). The
            // hint keeps the halt message honest; the halt itself fits
            // both causes (retrying neither helps).
            throw QrzUploadError.auth(
                "HTTP 403 — auth rejection or payload-triggered block "
                    + "(e.g. a call containing \"<script>\")")
        case 429:
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            throw QrzUploadError.rateLimited(retryAfter: retryAfter)
        default:
            throw QrzUploadError.server("HTTP \(http.statusCode)")
        }
        return String(decoding: data, as: UTF8.self)
    }
}
