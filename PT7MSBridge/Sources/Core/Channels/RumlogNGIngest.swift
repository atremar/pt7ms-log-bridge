import Foundation

/// Ingest TX: pushes records into RUMlogNG via the official SaveAdif scripting
/// command. The AppleScript executes off the main actor (WP-3 / C-03); errors
/// bubble to the hub, which decides on pending/failed marking and TCC handling.
@MainActor
struct RumlogNGIngest {
    func send(_ records: [AdifRecord]) async throws {
        let colorcode = SettingsStore.shared.settings.rumlogColorcode
        let adif = Self.injectColorcode(records.map(\.adifText).joined(), colorcode)
        try await RumlogImporter.saveAdif(adif)
    }

    /// Appends the RUMlogNG colorcode field inside every record (before
    /// `<EOR>`) when a color is configured (1–9); 0 leaves the ADIF
    /// untouched (RL's default rendering). The adifText uses uppercase
    /// `<EOR>` — the injection targets that exact spelling. Live-verified
    /// round-trip 31.12.2026 (research/rumlogng-readadif-fields.md,
    /// Abschnitt Colorcode).
    static func injectColorcode(_ adif: String, _ colorcode: Int) -> String {
        guard colorcode != 0 else { return adif }
        return adif.replacingOccurrences(
            of: "<EOR>",
            with: "<app_rumlog_colorcode:1>\(colorcode) <EOR>")
    }
}

/// Sendable stand-in for the AppleScript error payload. The error must cross
/// from the detached execution task back to the main actor, and `NSError`
/// with its `userInfo` dictionary is not Sendable — the two fields the hub
/// actually consumes (error number for the TCC check, message for logging)
/// travel in this struct instead.
struct RumlogScriptError: Error, Sendable {
    /// AppleScript error number; -1743 = missing Automation (TCC) permission.
    let code: Int
    let message: String
}

/// AppleScript plumbing for RUMlogNG (sdef commands `SaveAdif`/`ReadAdif`).
/// Every execution compiles a fresh NSAppleScript inside a detached task:
/// instances are never shared across threads (NSAppleScript is not
/// thread-safe), and no Apple event round trip blocks the main actor.
/// The Apple event would still LAUNCH a not-running target, so callers keep
/// their isRumlogRunning() guard (never-launch policy) before invoking.
enum RumlogImporter {
    static let bundleID = "de.dl2rum.RUMlogNG"

    static func saveAdif(_ adifText: String) async throws {
        // Escape for embedding inside an AppleScript string literal. Order
        // matters: the backslash must stay first. Control characters
        // (LF/CR/tab, e.g. in a free-text comment) would otherwise break the
        // script compile — map them to AppleScript escape sequences, which
        // the target decodes back to the original characters.
        let escaped = adifText
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        let source = """
        tell application id "\(bundleID)"
            SaveAdif "\(escaped)"
        end tell
        """
        // SaveAdif's text result carries no actionable information; errors
        // surface as RumlogScriptError. Explicit discard, same pattern as
        // checkAutomationPermission().
        _ = try await run(source)
    }

    /// Quick check that the app can send AppleEvents to RUMlogNG: a real,
    /// TCC-gated Apple Event — ReadAdif with a far-future anchor returns an
    /// empty result and never mutates. The old `name` query was resolved
    /// locally by AppleScript (no event, no TCC gate) and always reported
    /// granted — live-verified 26.12.2026. Callers keep their
    /// isRumlogRunning() guard (the event would launch a down target).
    static func checkAutomationPermission() async -> Bool {
        do {
            _ = try await readAdifSince(Date().addingTimeInterval(365 * 24 * 3600))
            return true
        } catch let error as RumlogScriptError {
            // -1743 is the TCC rejection; any other script error happened
            // after delivery — the event was gated and allowed.
            return error.code != -1743
        } catch {
            return true
        }
    }

    /// Exports ADIF text for all QSOs logged since the given date (SQL format
    /// "yyyy-MM-dd HH:mm:ss"), using RUMlogNG's ReadAdif command.
    static func readAdifSince(_ since: Date) async throws -> String {
        let sql = DateFormatter.sqlStamp.string(from: since)
        let source = """
        tell application id "\(bundleID)"
            ReadAdif "\(sql)"
        end tell
        """
        return try await run(source)
    }

    /// Compiles and executes `source` on a detached task and returns the
    /// script's text result ("" when the script has none). Awaiting `value`
    /// resumes the caller (main actor) with the result or error. AppleScript
    /// failures surface as `RumlogScriptError`, carrying the error number the
    /// hub needs for the TCC (-1743) branch.
    private static func run(_ source: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let script = NSAppleScript(source: source) else {
                throw RumlogScriptError(code: -1, message: "AppleScript could not be compiled.")
            }
            var errorInfo: NSDictionary?
            let result = script.executeAndReturnError(&errorInfo)
            if let err = errorInfo as? [String: Any] {
                throw RumlogScriptError(
                    code: (err[NSAppleScript.errorNumber] as? Int) ?? -2700,
                    message: (err[NSAppleScript.errorMessage] as? String) ?? "AppleScript execution failed."
                )
            }
            return result.stringValue ?? ""
        }.value
    }
}

private extension DateFormatter {
    /// SQL datetime for RUMlogNG's ReadAdif command; RUMlogNG compares in UTC,
    /// so the stamp must be formatted as UTC regardless of local timezone.
    static let sqlStamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
