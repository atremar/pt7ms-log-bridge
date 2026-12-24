import Foundation
import AppKit

/// Detects and removes the retired AutoImport LaunchAgents (the
/// pre-bridge fldigi → RUMlog pipeline). Running them in parallel with
/// the bridge imports every QSO twice into RUMlogNG, so upgraders get a
/// banner in the main window plus an entry in General → Startup with a
/// one-click removal: `launchctl bootout` (stop it now) and the plist
/// moved to the Trash (reversible — nothing is destroyed).
@MainActor
final class LegacyAgentStatus: ObservableObject {
    static let shared = LegacyAgentStatus()

    /// Every known name of the retired agents — the first version used
    /// the unsuffixed label, later versions ran one agent per fldigi
    /// instance.
    static let legacyFilenames = [
        "com.AutoImport.plist",
        "com.AutoImport1.plist",
        "com.AutoImport2.plist",
    ]

    @Published private(set) var agents: [URL] = []

    private init() {}

    /// The user's LaunchAgents folder.
    static func launchAgentsDirectory() -> URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LaunchAgents", isDirectory: true)
    }

    /// Pure scan over the given directory — unit-tested. The result keeps
    /// the fixed `legacyFilenames` order, independent of directory order.
    static func scan(directory: URL) -> [URL] {
        let fm = FileManager.default
        return legacyFilenames.compactMap { name in
            let url = directory.appendingPathComponent(name)
            return fm.fileExists(atPath: url.path) ? url : nil
        }
    }

    /// Refreshes the detected agents; logs a visible line while any are
    /// installed (the banner is the primary surface, the log the audit
    /// trail).
    func scan() {
        agents = Self.scan(directory: Self.launchAgentsDirectory())
        if !agents.isEmpty {
            BridgeLog.shared.info("Legacy AutoImport agents detected: "
                + agents.map(\.lastPathComponent).joined(separator: ", "))
        }
    }

    /// Removes every detected agent and re-scans. Returns the files that
    /// were actually moved to the Trash.
    @discardableResult
    func removeAll() -> [URL] {
        var removed: [URL] = []
        for agent in agents {
            if Self.remove(agent) {
                removed.append(agent)
            }
        }
        scan()
        return removed
    }

    /// One agent: boot it out (a not-loaded agent just errors — the plist
    /// removal is what retires it), then move the plist to the Trash.
    static func remove(_ agent: URL) -> Bool {
        bootOut(label: label(forPlistAt: agent))
        do {
            var trashedURL: NSURL?
            try FileManager.default.trashItem(at: agent, resultingItemURL: &trashedURL)
            BridgeLog.shared.info("Legacy agent moved to Trash: \(agent.lastPathComponent)")
            return true
        } catch {
            BridgeLog.shared.error("Failed to move legacy agent to Trash "
                + "(\(agent.lastPathComponent)): \(error.localizedDescription)")
            return false
        }
    }

    /// `launchctl bootout gui/<uid>/<label>` — a non-zero exit normally
    /// means "not loaded", which is fine: without its plist the agent
    /// never starts again either way.
    static func bootOut(label: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(getuid())/\(label)"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                BridgeLog.shared.info("launchctl bootout \(label): not loaded "
                    + "(exit \(process.terminationStatus)) — the Trash move retires it.")
            }
        } catch {
            BridgeLog.shared.error("launchctl bootout \(label) could not run: "
                + error.localizedDescription)
        }
    }

    /// The launchd label: the plist's `Label` key, falling back to the
    /// file name (`com.AutoImport1.plist` → `com.AutoImport1`).
    static func label(forPlistAt url: URL) -> String {
        do {
            let data = try Data(contentsOf: url)
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
            if let dict = plist as? [String: Any],
               let label = dict["Label"] as? String, !label.isEmpty {
                return label
            }
            BridgeLog.shared.info("Legacy agent plist without usable Label key, "
                + "deriving label from file name: \(url.lastPathComponent)")
        } catch {
            BridgeLog.shared.info("Legacy agent plist unreadable, "
                + "deriving label from file name: \(url.lastPathComponent)")
        }
        return url.deletingPathExtension().lastPathComponent
    }
}
