import Foundation
import Security

enum KeychainError: Error {
    case unexpectedStatus(OSStatus)
}

/// Keychain access for secrets. Design doc decision: API keys and passwords
/// live ONLY in the macOS Keychain — never in the repo, never in plaintext
/// state files (settings.json / store.json / fanout.json).
enum KeychainStore {
    private static let service = "PT7MS Bridge"
    /// Per-callsign accounts: `qrz.apikey.<CALL>`. Callsigns are stored
    /// uppercase (UI folds input); the account keeps the callsign verbatim
    /// after that fold, including suffixes like `PT7MS/M`.
    private static let qrzCallAccountPrefix = "qrz.apikey."

    // MARK: - QRZ API key (per callsign)

    /// Stores the API key for one callsign. The callsign is folded to
    /// uppercase here so every caller gets the same account name.
    static func saveQRZAPIKey(_ key: String, for callsign: String) throws {
        try save(key, account: qrzCallAccountPrefix + callsign.uppercased())
    }

    /// Returns the stored key for a callsign or nil when absent/unreadable.
    /// The lookup folds to uppercase, matching the save-side fold.
    static func loadQRZAPIKey(for callsign: String) -> String? {
        load(account: qrzCallAccountPrefix + callsign.uppercased())
    }

    static func deleteQRZAPIKey(for callsign: String) {
        delete(account: qrzCallAccountPrefix + callsign.uppercased())
    }

    /// All callsigns that have a per-callsign key stored, sorted.
    static func qrzAPIKeyCallsigns() -> [String] {
        var query = baseQuery(account: "")
        query.removeValue(forKey: kSecAttrAccount as String)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        guard status == errSecSuccess, let list = items as? [[String: Any]] else {
            if status != errSecItemNotFound {
                BridgeLog.shared.error("Keychain enumeration failed (OSStatus \(status)).")
            }
            return []
        }
        let accounts = list.compactMap { $0[kSecAttrAccount as String] as? String }
        let callsigns = accounts.compactMap { account -> String? in
            guard account.hasPrefix(qrzCallAccountPrefix) else { return nil }
            let call = String(account.dropFirst(qrzCallAccountPrefix.count))
            return call.isEmpty ? nil : call
        }
        return callsigns.sorted()
    }

    // MARK: - Club Log API token

    /// Single account for the Club Log REST API token (`cl_…`, created in
    /// the Club Log web UI under Settings → API). One token serves every
    /// callsign on the account; the QSO's STATION_CALLSIGN picks the log.
    private static let clublogTokenAccount = "clublog.token"

    static func saveClubLogToken(_ token: String) throws {
        try save(token.trimmingCharacters(in: .whitespacesAndNewlines),
                 account: clublogTokenAccount)
    }

    /// Returns the stored token or nil when absent/unreadable.
    static func loadClubLogToken() -> String? {
        load(account: clublogTokenAccount)
    }

    static func deleteClubLogToken() {
        delete(account: clublogTokenAccount)
    }

    /// True when a token item exists. Attribute-only check on purpose:
    /// reading the secret (kSecReturnData) trips the keychain ACL prompt
    /// whenever the calling build's signature differs from the item's —
    /// with ad-hoc dev builds that is every rebuild. The token data is
    /// read by the engine at upload time instead.
    static func hasClubLogToken() -> Bool {
        var query = baseQuery(account: clublogTokenAccount)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default:
            BridgeLog.shared.error("Keychain existence check failed (OSStatus \(status)).")
            return false
        }
    }

    // MARK: - Generic SecItem helpers

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func save(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        // Replace semantics: delete any existing item first so a changed key
        // always ends up as the single stored value.
        SecItemDelete(baseQuery(account: account) as CFDictionary)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            BridgeLog.shared.error("Keychain save failed (OSStatus \(status)) for account \(account).")
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private static func load(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            if status != errSecItemNotFound {
                BridgeLog.shared.error("Keychain load failed (OSStatus \(status)) for account \(account).")
            }
            return nil
        }
        guard let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(account: String) {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            BridgeLog.shared.error("Keychain delete failed (OSStatus \(status)) for account \(account).")
        }
    }
}
