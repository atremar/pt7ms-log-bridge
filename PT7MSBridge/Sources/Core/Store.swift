import Foundation

struct ImportEntry: Codable, Equatable {
    var record: AdifRecord
    var importedAt: Date?
    var status: Status
    /// The sniffed wire format of the datagram this record arrived in
    /// (UDP In only; nil for fldigi-file entries). Displayed in the History.
    var sourceFormat: String? = nil

    enum Status: String, Codable {
        case pending, imported, error
    }
}

/// App settings, persisted as JSON.
struct AppSettings: Codable, Equatable {
    /// ADIF batch archive of the ingest route (fldigi) on disk — RX debug
    /// evidence, off by default. QSO history is always kept; this only
    /// controls the raw batch backups.
    var archiveIngest: Bool
    /// Raw-datagram archive of the fan-out route (N1MM UDP) on disk — RX
    /// debug evidence for the edit/delete flows, off by default.
    var udpArchiveEnabled: Bool
    /// Directory for archived UDP datagrams. Stored with `~` like the other
    /// paths; the default mirrors the pre-setting location (`archivePath`
    /// plus `/udp-n1mm`).
    var udpArchivePath: String
    /// Verify imports by re-reading RUMlogNG's log after each batch.
    var verifyImports: Bool
    /// ADIF log watched by the "fldigi" channel. Stored with `~` so the
    /// default stays portable across home directories.
    var fldigiLogPath: String
    /// File the bridge log is written to (rotated bridge.log1…5 alongside).
    var bridgeLogPath: String
    /// Directory for archived ADIF batches.
    var archivePath: String
    /// Empties fldigi's temp/log.adif after a fully successful import batch
    /// (the old LaunchAgents' `rm -f` behaviour). fldigi recreates the file on
    /// the next logged QSO; the transitory-temp semantics are documented in
    /// the fldigi manual. Disable when another program monitors the same file.
    var clearSourceAfterImport: Bool
    /// Whether the fldigi RX channel is watched and imported at all. Off
    /// stops the whole ingest stretch: no watching, no imports, no retries;
    /// pending records stay pending (nothing is lost).
    var fldigiEnabled: Bool
    /// UDP port of the N1MM-compatible contact broadcast listener (fan-out
    /// route). 12060 is the ecosystem default (N1MM+, MacLoggerDX, RUMlogNG).
    var udpPort: Int
    /// Whether the N1MM UDP listener is active.
    var udpEnabled: Bool
    /// Whether the ADIF UDP observation listener is active (design doc
    /// "UDP ADIF": receive + log only, no routing yet).
    var adifUdpEnabled: Bool
    /// UDP port of the ADIF broadcast listener. 2333 is the WSJT-X
    /// "Secondary UDP Server – logged contact ADIF broadcast" default —
    /// the de-facto reference (fldigi, GridTracker, CQRLog, Winlog32);
    /// not an ADIF standard (the spec defines no transport).
    var adifUdpPort: Int
    /// Raw-datagram archive of the UDP In observation channel — RX debug
    /// evidence for the format analysis, off by default.
    var adifUdpArchiveEnabled: Bool
    /// Directory for archived UDP In datagrams (tilde-prefixed like the other
    /// paths; the default mirrors `archivePath` plus `/udp-in`).
    var adifUdpArchivePath: String
    /// Role of the UDP In listener (design doc "UDP-Listener-Rollen"):
    /// observation (log only, default) or ingest (SaveAdif into RUMlogNG —
    /// the loop closes through the SSOT).
    var adifUdpRole: UdpInRole
    /// Cloud-TX opt-in: upload fan-out records to the qrz.com logbook.
    var qrzEnabled: Bool
    /// Cloud-TX opt-in: upload fan-out records to Club Log (REST API v1,
    /// INSERT-only in phase 1). The API token lives in the Keychain.
    var clublogEnabled: Bool
    /// Bridge-log timestamp style: UTC with `Z` suffix (default) or local
    /// time with numeric offset.
    var logTimestampUTC: Bool
    /// RUMlogNG autostart (opt-in, design doc Offene Punkt 5): when on, the
    /// Bridge launches RUMlogNG whenever it detects it down. Off by default
    /// — the user decides (the Bridge never launches it uninvited).
    var rumlogAutostart: Bool
    /// Role of the File In channel (design doc "ADIF-Rollen"): Compare (the
    /// RUMlogNG ADIF export → the cloud logbooks, the server dedupe
    /// reports) or RUMlogNG Ingest (a foreign log → SaveAdif). Compare
    /// assumes the file is a RUMlogNG export — the caption warns.
    var fileInRole: FileInRole
    /// File-In Compare: the logbooks the file is checked against (design
    /// doc "Upload-Invariante"). A target is checked when it is enabled
    /// in TX settings AND selected here; targets that cannot be checked
    /// (Club Log until its query endpoint lands) get nothing from the
    /// File-In flow.
    var fileInCompareTargets: Set<String>
    /// File-In watchfolder (design doc "File-In-Watchfolder", 29.12.2026):
    /// when on, the inbox folder is watched and new .adif files run
    /// through the same flow as a picker selection. Off by default — a
    /// silent ingest of dropped files must never surprise.
    var fileInWatchfolderEnabled: Bool
    /// Global hotkey ⌃⌥B (design doc "Globaler Hotkey", 29.12.2026):
    /// opens the Bridge window from any app. The combination is fixed —
    /// the toggle is the only configuration. On by default (the feature
    /// is the point); switch it off if another tool owns ⌃⌥B.
    var hotkeyEnabled: Bool
    /// RUMlogNG colorcode for SaveAdif-imported QSOs (design doc
    /// "Colorcode", 31.12.2026): 0 = off (no field sent — RL's default
    /// rendering), 1–9 = one of RL's nine QSO colors. The rows for
    /// Bridge-imported QSOs are then visible at a glance in RL's log
    /// table. Global for all ingest paths (fldigi, File In, UDP In) —
    /// the semantic is "imported via the Bridge", not the source channel.
    var rumlogColorcode: Int
    /// Auto-update check (design doc "Auto-Update (Sparkle 2)",
    /// 30.12.2026): when on, the Bridge checks the Sparkle appcast about
    /// once a day and offers the download. Off by default — the only new
    /// network contact of the app stays opt-in (same philosophy as the
    /// RUMlogNG autostart). settings.json is the single source of truth;
    /// Sparkle's own UserDefaults copy is only a mirror.
    var updateCheckEnabled: Bool

    static let `default` = AppSettings(
        archiveIngest: false,
        udpArchiveEnabled: false,
        udpArchivePath: "~/Documents/PT7MSbridge/archive/udp-n1mm",
        verifyImports: false,
        fldigiLogPath: "~/.fldigi/temp/log.adif",
        bridgeLogPath: "~/Documents/PT7MSbridge/bridge.log",
        archivePath: "~/Documents/PT7MSbridge/archive",
        clearSourceAfterImport: true,
        fldigiEnabled: true,
        udpPort: 12060,
        udpEnabled: true,
        qrzEnabled: false,
        clublogEnabled: false,
        logTimestampUTC: true,
        rumlogAutostart: false,
        fileInRole: .compare,
        fileInCompareTargets: ["qrz", "clublog"],
        fileInWatchfolderEnabled: false,
        hotkeyEnabled: true,
        updateCheckEnabled: false,
        rumlogColorcode: 0,
        adifUdpEnabled: false,
        adifUdpPort: 2333,
        adifUdpArchiveEnabled: false,
        adifUdpArchivePath: "~/Documents/PT7MSbridge/archive/udp-in",
        adifUdpRole: .observation
    )

    init(archiveIngest: Bool, udpArchiveEnabled: Bool, udpArchivePath: String,
         verifyImports: Bool,
         fldigiLogPath: String, bridgeLogPath: String, archivePath: String,
         clearSourceAfterImport: Bool, fldigiEnabled: Bool, udpPort: Int,
         udpEnabled: Bool, qrzEnabled: Bool, clublogEnabled: Bool,
         logTimestampUTC: Bool,
         rumlogAutostart: Bool = false,
         fileInRole: FileInRole = .compare,
         fileInCompareTargets: Set<String> = ["qrz", "clublog"],
         fileInWatchfolderEnabled: Bool = false,
         hotkeyEnabled: Bool = true,
         updateCheckEnabled: Bool = false,
         rumlogColorcode: Int = 0,
         adifUdpEnabled: Bool = false, adifUdpPort: Int = 2333,
         adifUdpArchiveEnabled: Bool = false,
         adifUdpArchivePath: String = "~/Documents/PT7MSbridge/archive/udp-in",
         adifUdpRole: UdpInRole = .observation) {
        self.archiveIngest = archiveIngest
        self.udpArchiveEnabled = udpArchiveEnabled
        self.udpArchivePath = udpArchivePath
        self.verifyImports = verifyImports
        self.fldigiLogPath = fldigiLogPath
        self.bridgeLogPath = bridgeLogPath
        self.archivePath = archivePath
        self.clearSourceAfterImport = clearSourceAfterImport
        self.fldigiEnabled = fldigiEnabled
        self.udpPort = udpPort
        self.udpEnabled = udpEnabled
        self.adifUdpEnabled = adifUdpEnabled
        self.adifUdpPort = adifUdpPort
        self.adifUdpArchiveEnabled = adifUdpArchiveEnabled
        self.adifUdpArchivePath = adifUdpArchivePath
        self.adifUdpRole = adifUdpRole
        self.qrzEnabled = qrzEnabled
        self.clublogEnabled = clublogEnabled
        self.logTimestampUTC = logTimestampUTC
        self.rumlogAutostart = rumlogAutostart
        self.fileInRole = fileInRole
        self.fileInCompareTargets = fileInCompareTargets
        self.fileInWatchfolderEnabled = fileInWatchfolderEnabled
        self.hotkeyEnabled = hotkeyEnabled
        self.updateCheckEnabled = updateCheckEnabled
        self.rumlogColorcode = rumlogColorcode
    }

    /// Legacy archive-directory defaults from before the 24.12.2026 rename
    /// (`udp` → `udp-n1mm` for the N1MM listener, `adif` → `udp-in` for the
    /// UDP In channel). Settings written before the rename carry these — a
    /// persisted value that equals the old default is migrated to the new
    /// one; an explicitly customized path is left untouched.
    private static let legacyUdpArchivePath = "~/Documents/PT7MSbridge/archive/udp"
    private static let legacyAdifUdpArchivePath = "~/Documents/PT7MSbridge/archive/adif"

    private static func migrateRenamedDefault(_ path: String, oldDefault: String,
                                              newDefault: String) -> String {
        path == oldDefault ? newDefault : path
    }

    /// Backward-compatible decoding: settings.json files written before a
    /// field existed fall back to the default instead of failing.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // History is always kept; the archives are opt-in (RX debug only)
        // and default to off — missing keys decode to the same off defaults.
        archiveIngest = try container.decodeIfPresent(Bool.self, forKey: .archiveIngest)
            ?? AppSettings.default.archiveIngest
        udpArchiveEnabled = try container.decodeIfPresent(Bool.self, forKey: .udpArchiveEnabled)
            ?? AppSettings.default.udpArchiveEnabled
        udpArchivePath = Self.migrateRenamedDefault(
            try container.decodeIfPresent(String.self, forKey: .udpArchivePath)
                ?? AppSettings.default.udpArchivePath,
            oldDefault: Self.legacyUdpArchivePath,
            newDefault: AppSettings.default.udpArchivePath)
        verifyImports = try container.decodeIfPresent(Bool.self, forKey: .verifyImports)
            ?? AppSettings.default.verifyImports
        fldigiLogPath = try container.decodeIfPresent(String.self, forKey: .fldigiLogPath)
            ?? AppSettings.default.fldigiLogPath
        bridgeLogPath = try container.decodeIfPresent(String.self, forKey: .bridgeLogPath)
            ?? AppSettings.default.bridgeLogPath
        archivePath = try container.decodeIfPresent(String.self, forKey: .archivePath)
            ?? AppSettings.default.archivePath
        clearSourceAfterImport = try container.decodeIfPresent(Bool.self, forKey: .clearSourceAfterImport)
            ?? AppSettings.default.clearSourceAfterImport
        fldigiEnabled = try container.decodeIfPresent(Bool.self, forKey: .fldigiEnabled)
            ?? AppSettings.default.fldigiEnabled
        udpPort = try container.decodeIfPresent(Int.self, forKey: .udpPort)
            ?? AppSettings.default.udpPort
        udpEnabled = try container.decodeIfPresent(Bool.self, forKey: .udpEnabled)
            ?? AppSettings.default.udpEnabled
        adifUdpEnabled = try container.decodeIfPresent(Bool.self, forKey: .adifUdpEnabled)
            ?? AppSettings.default.adifUdpEnabled
        adifUdpPort = try container.decodeIfPresent(Int.self, forKey: .adifUdpPort)
            ?? AppSettings.default.adifUdpPort
        adifUdpArchiveEnabled = try container.decodeIfPresent(Bool.self, forKey: .adifUdpArchiveEnabled)
            ?? AppSettings.default.adifUdpArchiveEnabled
        adifUdpArchivePath = Self.migrateRenamedDefault(
            try container.decodeIfPresent(String.self, forKey: .adifUdpArchivePath)
                ?? AppSettings.default.adifUdpArchivePath,
            oldDefault: Self.legacyAdifUdpArchivePath,
            newDefault: AppSettings.default.adifUdpArchivePath)
        // Lenient role decode: an unknown value (a future role) must never
        // break settings loading — fall back to the default role.
        adifUdpRole = UdpInRole(
            rawValue: try container.decodeIfPresent(String.self, forKey: .adifUdpRole) ?? ""
        ) ?? AppSettings.default.adifUdpRole
        qrzEnabled = try container.decodeIfPresent(Bool.self, forKey: .qrzEnabled)
            ?? AppSettings.default.qrzEnabled
        clublogEnabled = try container.decodeIfPresent(Bool.self, forKey: .clublogEnabled)
            ?? AppSettings.default.clublogEnabled
        logTimestampUTC = try container.decodeIfPresent(Bool.self, forKey: .logTimestampUTC)
            ?? AppSettings.default.logTimestampUTC
        rumlogAutostart = try container.decodeIfPresent(Bool.self, forKey: .rumlogAutostart)
            ?? AppSettings.default.rumlogAutostart
        // Lenient role decode: an unknown value (a future role) must never
        // break settings loading.
        fileInRole = FileInRole(
            rawValue: try container.decodeIfPresent(String.self, forKey: .fileInRole) ?? ""
        ) ?? AppSettings.default.fileInRole
        fileInCompareTargets = try container.decodeIfPresent(Set<String>.self, forKey: .fileInCompareTargets)
            ?? AppSettings.default.fileInCompareTargets
        fileInWatchfolderEnabled = try container.decodeIfPresent(Bool.self, forKey: .fileInWatchfolderEnabled)
            ?? AppSettings.default.fileInWatchfolderEnabled
        hotkeyEnabled = try container.decodeIfPresent(Bool.self, forKey: .hotkeyEnabled)
            ?? AppSettings.default.hotkeyEnabled
        updateCheckEnabled = try container.decodeIfPresent(Bool.self, forKey: .updateCheckEnabled)
            ?? AppSettings.default.updateCheckEnabled
        rumlogColorcode = try container.decodeIfPresent(Int.self, forKey: .rumlogColorcode)
            ?? AppSettings.default.rumlogColorcode
    }

    func with(archiveIngest: Bool? = nil, udpArchiveEnabled: Bool? = nil,
              udpArchivePath: String? = nil, verifyImports: Bool? = nil,
              fldigiLogPath: String? = nil,
              bridgeLogPath: String? = nil, archivePath: String? = nil,
              clearSourceAfterImport: Bool? = nil, fldigiEnabled: Bool? = nil,
              udpPort: Int? = nil,
              udpEnabled: Bool? = nil,
              adifUdpEnabled: Bool? = nil, adifUdpPort: Int? = nil,
              adifUdpArchiveEnabled: Bool? = nil, adifUdpArchivePath: String? = nil,
              adifUdpRole: UdpInRole? = nil,
              qrzEnabled: Bool? = nil,
              clublogEnabled: Bool? = nil, logTimestampUTC: Bool? = nil,
              rumlogAutostart: Bool? = nil,
              fileInRole: FileInRole? = nil,
              fileInCompareTargets: Set<String>? = nil,
              fileInWatchfolderEnabled: Bool? = nil,
              hotkeyEnabled: Bool? = nil,
              updateCheckEnabled: Bool? = nil,
              rumlogColorcode: Int? = nil) -> AppSettings {
        AppSettings(
            archiveIngest: archiveIngest ?? self.archiveIngest,
            udpArchiveEnabled: udpArchiveEnabled ?? self.udpArchiveEnabled,
            udpArchivePath: udpArchivePath ?? self.udpArchivePath,
            verifyImports: verifyImports ?? self.verifyImports,
            fldigiLogPath: fldigiLogPath ?? self.fldigiLogPath,
            bridgeLogPath: bridgeLogPath ?? self.bridgeLogPath,
            archivePath: archivePath ?? self.archivePath,
            clearSourceAfterImport: clearSourceAfterImport ?? self.clearSourceAfterImport,
            fldigiEnabled: fldigiEnabled ?? self.fldigiEnabled,
            udpPort: udpPort ?? self.udpPort,
            udpEnabled: udpEnabled ?? self.udpEnabled,
            qrzEnabled: qrzEnabled ?? self.qrzEnabled,
            clublogEnabled: clublogEnabled ?? self.clublogEnabled,
            logTimestampUTC: logTimestampUTC ?? self.logTimestampUTC,
            rumlogAutostart: rumlogAutostart ?? self.rumlogAutostart,
            fileInRole: fileInRole ?? self.fileInRole,
            fileInCompareTargets: fileInCompareTargets ?? self.fileInCompareTargets,
            fileInWatchfolderEnabled: fileInWatchfolderEnabled ?? self.fileInWatchfolderEnabled,
            hotkeyEnabled: hotkeyEnabled ?? self.hotkeyEnabled,
            updateCheckEnabled: updateCheckEnabled ?? self.updateCheckEnabled,
            rumlogColorcode: rumlogColorcode ?? self.rumlogColorcode,
            adifUdpEnabled: adifUdpEnabled ?? self.adifUdpEnabled,
            adifUdpPort: adifUdpPort ?? self.adifUdpPort,
            adifUdpArchiveEnabled: adifUdpArchiveEnabled ?? self.adifUdpArchiveEnabled,
            adifUdpArchivePath: adifUdpArchivePath ?? self.adifUdpArchivePath,
            adifUdpRole: adifUdpRole ?? self.adifUdpRole
        )
    }

    /// The setting as an absolute URL (~ expanded).
    var fldigiLogURL: URL {
        URL(fileURLWithPath: (fldigiLogPath as NSString).expandingTildeInPath)
    }

    var bridgeLogURL: URL {
        URL(fileURLWithPath: (bridgeLogPath as NSString).expandingTildeInPath)
    }

    var archiveDirURL: URL {
        URL(fileURLWithPath: (archivePath as NSString).expandingTildeInPath)
    }

    var udpArchiveDirURL: URL {
        URL(fileURLWithPath: (udpArchivePath as NSString).expandingTildeInPath)
    }

    /// The adifUdpArchiveDirURL as an absolute URL (~ expanded).
    var adifUdpArchiveDirURL: URL {
        URL(fileURLWithPath: (adifUdpArchivePath as NSString).expandingTildeInPath)
    }

    /// Names of the fields that differ between two settings snapshots —
    /// the settings-change log line reports these instead of dumping the
    /// whole struct. New fields extend this list by one line.
    func changedKeys(vs other: AppSettings) -> [String] {
        var keys: [String] = []
        if archiveIngest != other.archiveIngest { keys.append("archiveIngest") }
        if udpArchiveEnabled != other.udpArchiveEnabled { keys.append("udpArchiveEnabled") }
        if udpArchivePath != other.udpArchivePath { keys.append("udpArchivePath") }
        if verifyImports != other.verifyImports { keys.append("verifyImports") }
        if fldigiLogPath != other.fldigiLogPath { keys.append("fldigiLogPath") }
        if bridgeLogPath != other.bridgeLogPath { keys.append("bridgeLogPath") }
        if archivePath != other.archivePath { keys.append("archivePath") }
        if clearSourceAfterImport != other.clearSourceAfterImport { keys.append("clearSourceAfterImport") }
        if fldigiEnabled != other.fldigiEnabled { keys.append("fldigiEnabled") }
        if udpPort != other.udpPort { keys.append("udpPort") }
        if udpEnabled != other.udpEnabled { keys.append("udpEnabled") }
        if adifUdpEnabled != other.adifUdpEnabled { keys.append("adifUdpEnabled") }
        if adifUdpPort != other.adifUdpPort { keys.append("adifUdpPort") }
        if adifUdpArchiveEnabled != other.adifUdpArchiveEnabled { keys.append("adifUdpArchiveEnabled") }
        if adifUdpArchivePath != other.adifUdpArchivePath { keys.append("adifUdpArchivePath") }
        if adifUdpRole != other.adifUdpRole { keys.append("adifUdpRole") }
        if qrzEnabled != other.qrzEnabled { keys.append("qrzEnabled") }
        if clublogEnabled != other.clublogEnabled { keys.append("clublogEnabled") }
        if logTimestampUTC != other.logTimestampUTC { keys.append("logTimestampUTC") }
        if rumlogAutostart != other.rumlogAutostart { keys.append("rumlogAutostart") }
        if fileInRole != other.fileInRole { keys.append("fileInRole") }
        if fileInCompareTargets != other.fileInCompareTargets { keys.append("fileInCompareTargets") }
        if fileInWatchfolderEnabled != other.fileInWatchfolderEnabled { keys.append("fileInWatchfolderEnabled") }
        if hotkeyEnabled != other.hotkeyEnabled { keys.append("hotkeyEnabled") }
        if updateCheckEnabled != other.updateCheckEnabled { keys.append("updateCheckEnabled") }
        if rumlogColorcode != other.rumlogColorcode { keys.append("rumlogColorcode") }
        return keys
    }
}

/// Role of a UDP listener (design doc "UDP-Listener-Rollen"). Encoded as a
/// string; unknown values in settings.json decode leniently to `.observation`
/// (a future role value must never break settings loading).
enum UdpInRole: String, Codable {
    case observation
    case ingest
    case routing
}

/// Role of the File In channel (design doc "ADIF-Rollen"): Compare (the
/// RUMlogNG ADIF export → the cloud logbooks directly, the server dedupe
/// reports) or RUMlogNG Ingest (a foreign log → SaveAdif into RUMlogNG).
enum FileInRole: String, Codable {
    case compare
    case ingest
}



extension UdpInRole {
    /// Short label for UI badges (the Routing page node).
    var shortLabel: String {
        switch self {
        case .observation: return "Observe"
        case .ingest: return "Ingest"
        case .routing: return "Routing"
        }
    }
}

extension FileInRole {
    /// Short label for UI badges (the Routing page node).
    var shortLabel: String {
        switch self {
        case .compare: return "Compare"
        case .ingest: return "Ingest"
        }
    }
}

/// JSON-backed persistent store (design doc decision: JSON over SQLite).
/// Writes are coalesced: mutations set a dirty flag and one debounced flush
/// writes the file; `flushNow()` forces the write on teardown and after
/// user-visible resets (review C-14).
final class Store: @unchecked Sendable {
    private(set) var knownKeys: Set<String> = []
    private(set) var entries: [ImportEntry] = []
    /// Status populations, maintained incrementally on every mutation so the
    /// per-event count emission stays O(1) (review C-14).
    private(set) var pendingCount = 0
    private(set) var importedCount = 0
    private(set) var failedCount = 0

    private let fileURL: URL
    /// nil disables both history and archive writes (pass-through mode).
    let settings: AppSettings
    /// Directory holding archived ADIF batches, or nil when saving is off.
    private let archiveDir: URL?

    init(fileURL: URL? = nil, settings: AppSettings = .default, baseDirectory: URL? = nil) {
        let dir = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PT7MS Bridge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? dir.appendingPathComponent("store.json")
        self.settings = settings
        // Injected stores (tests) keep the archive next to their files;
        // production uses the configured archive directory.
        let resolvedArchive: URL
        if let baseDirectory {
            resolvedArchive = baseDirectory.appendingPathComponent("archive", isDirectory: true)
        } else if fileURL != nil {
            resolvedArchive = dir.appendingPathComponent("archive", isDirectory: true)
        } else {
            resolvedArchive = settings.archiveDirURL
        }
        // The archive is opt-in; history is always kept.
        if settings.archiveIngest {
            self.archiveDir = resolvedArchive
            try? FileManager.default.createDirectory(at: resolvedArchive, withIntermediateDirectories: true)
        } else {
            self.archiveDir = nil
        }
        load()
    }

    /// Adds records not seen before; returns the actually-new records.
    /// `sourceFormat` carries the sniffed wire format (UDP In History).
    func add(_ records: [AdifRecord], sourceFormat: String? = nil) -> [AdifRecord] {
        var fresh: [AdifRecord] = []
        for r in records where !knownKeys.contains(r.dedupeKey) {
            knownKeys.insert(r.dedupeKey)
            // History is always kept; only the disk archive is opt-in.
            entries.append(ImportEntry(record: r, importedAt: nil, status: .pending,
                                       sourceFormat: sourceFormat))
            pendingCount += 1
            fresh.append(r)
        }
        if !fresh.isEmpty { persist() }
        return fresh
    }

    /// Marks a whole import batch as imported with a single index pass and
    /// one debounced persist (review C-14: no per-record scans or writes).
    /// Records are unique by dedupe key, so key matching is equivalent to
    /// the previous full-record comparison.
    func markImported(_ records: [AdifRecord]) {
        update(records, matching: .pending) { idx in
            entries[idx].status = .imported
            entries[idx].importedAt = Date()
            pendingCount -= 1
            importedCount += 1
        }
    }

    func markFailed(_ records: [AdifRecord]) {
        update(records, matching: .pending) { idx in
            entries[idx].status = .error
            pendingCount -= 1
            failedCount += 1
        }
    }

    /// Requeues failed records for another import attempt.
    func markPending(_ records: [AdifRecord]) {
        update(records, matching: .error) { idx in
            entries[idx].status = .pending
            entries[idx].importedAt = nil
            failedCount -= 1
            pendingCount += 1
        }
    }

    /// Applies a mutation to all batch records whose entry still carries the
    /// given status. One O(E) index pass, one debounced persist per batch.
    private func update(_ records: [AdifRecord], matching status: ImportEntry.Status,
                        _ mutate: (Int) -> Void) {
        guard !records.isEmpty else { return }
        var indexByKey: [String: Int] = [:]
        for (idx, entry) in entries.enumerated() where entry.status == status {
            indexByKey[entry.record.dedupeKey] = idx
        }
        var touched = false
        for record in records {
            // Re-check the status: a record listed twice in the batch must
            // not flip the same entry (and its counters) twice.
            guard let idx = indexByKey[record.dedupeKey],
                  entries[idx].status == status else { continue }
            mutate(idx)
            touched = true
        }
        if touched { persist() }
    }

    /// Archives one import batch as an ADIF file; returns nil when archiving
    /// is disabled (opt-in setting).
    func archiveBatch(_ records: [AdifRecord], ok: Bool) -> URL? {
        guard settings.archiveIngest, let archiveDir else { return nil }
        let day = DateFormatter.directoryStamp.string(from: Date())
        let dir = archiveDir.appendingPathComponent(day, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "\(ok ? "" : "failed-")\(DateFormatter.batchStamp.string(from: Date())).adif"
        let url = dir.appendingPathComponent(name)
        let text = records.map(\.adifText).joined()
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            BridgeLog.shared.error("Failed to archive batch: \(error.localizedDescription)")
            return nil
        }
    }

    /// Removes imported entries from the visible history. Dedupe memory
    /// (knownKeys) is kept and persisted independently, so QSOs already in
    /// RUMlogNG are never re-imported from fldigi's (never truncated) log.adif;
    /// pending/error entries stay untouched (nothing unsent is lost).
    func clearHistory() {
        entries.removeAll { $0.status == .imported }
        importedCount = 0
        // User-visible reset: durable immediately, not via the debounced flush.
        persist()
        flushNow()
    }

    /// Full ingest reset (UI "Reset all…"): drops every entry (imported,
    /// pending, failed) AND the dedupe memory. Consequence — warned about in
    /// the confirmation dialog: content still present in fldigi's log.adif
    /// is imported into RUMlogNG again.
    @discardableResult
    func clearAll() -> Int {
        let removed = entries.count
        entries.removeAll()
        knownKeys.removeAll()
        pendingCount = 0
        importedCount = 0
        failedCount = 0
        // User-visible reset: durable immediately, not via the debounced flush.
        persist()
        flushNow()
        return removed
    }

    var pending: [ImportEntry] { entries.filter { $0.status == .pending } }
    var imported: [ImportEntry] { entries.filter { $0.status == .imported } }
    var failed: [ImportEntry] { entries.filter { $0.status == .error } }

    // MARK: - Persistence

    /// On-disk format for store.json. Dedupe keys are persisted independently
    /// of the visible history: clearing the history must not let fldigi's
    /// log.adif re-import old QSOs after a restart.
    private struct StoreFile: Codable {
        var knownKeys: Set<String>
        var entries: [ImportEntry]
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let file = try? JSONDecoder().decode(StoreFile.self, from: data) {
            entries = file.entries
            // Union, not assignment: entries are authoritative even if the
            // persisted key set ever drifts (older writes, manual edits).
            knownKeys = file.knownKeys.union(file.entries.map(\.record.dedupeKey))
        } else if let legacy = try? JSONDecoder().decode([ImportEntry].self, from: data) {
            // Pre-StoreFile format: bare [ImportEntry] array.
            entries = legacy
            knownKeys = Set(legacy.map(\.record.dedupeKey))
        }
        rebuildCounts()
    }

    /// Recomputes the cached status populations after loading.
    private func rebuildCounts() {
        pendingCount = 0
        importedCount = 0
        failedCount = 0
        for entry in entries {
            switch entry.status {
            case .pending: pendingCount += 1
            case .imported: importedCount += 1
            case .error: failedCount += 1
            }
        }
    }

    // MARK: - Debounced persistence

    /// Debounce window for store writes: bursts coalesce into one write
    /// instead of one full encode per mutation (review C-14).
    private static let persistDebounce: TimeInterval = 1.5
    private var isDirty = false
    private var persistTimer: Timer?

    /// Marks the store dirty and schedules a single coalesced flush.
    private func persist() {
        isDirty = true
        guard persistTimer == nil else { return }
        persistTimer = Timer.scheduledTimer(withTimeInterval: Self.persistDebounce, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.flushNow() }
        }
    }

    /// Synchronous write of pending mutations: teardown paths (engine stop /
    /// app termination) and user-visible resets must not lose state.
    func flushNow() {
        persistTimer?.invalidate()
        persistTimer = nil
        guard isDirty else { return }
        isDirty = false
        let file = StoreFile(knownKeys: knownKeys, entries: entries)
        do {
            try JSONEncoder().encode(file).write(to: fileURL, options: .atomic)
        } catch {
            BridgeLog.shared.error("Failed to persist store: \(error.localizedDescription)")
        }
    }
}

private extension DateFormatter {
    static let directoryStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static let batchStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f
    }()
}
