import SwiftUI

/// Reusable popover building block: one row per channel. Channels provide a
/// `ChannelHealth` provider; the popover only maps health → view, so a new
/// channel (clublog, file RX, WSJT-X) plugs in with one provider and one
/// line in the popover builder — no duplicated view logic.
struct ChannelRow: View {
    let data: ChannelHealth

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(data.severity.dotColor)
                    .frame(width: 8, height: 8)
                Text(data.id.displayName)
                    .font(.caption.weight(.medium))
                Text(data.stateText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let stats = data.statsText {
                    HStack(spacing: 0) {
                        Text(stats)
                        if let failed = data.statsFailedText {
                            Text(failed)
                                .foregroundStyle(.red)
                        }
                    }
                    .font(.caption2)
                    .monospacedDigit()
                }
            }
            if data.severity == .attention, let failure = data.detailText {
                Text(failure)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
    }

    /// Renderer mapping: severity → the popover's three-color dot language.
    /// The main window keeps its stretch-wide amber convention.
}

// MARK: - Shared severity color (one mapping, no second place)

extension ChannelSeverity {
    /// The shared three-color mapping for channel dots and routing edges
    /// — one place, no second color mapping (design doc). Lives in the
    /// app layer: `Color` needs SwiftUI.
    var dotColor: Color {
        switch self {
        case .off: return .gray
        case .healthy: return .green
        case .attention: return .red
        }
    }
}

// MARK: - Health providers (fldigi RX + RUMlogNG target)

extension StatusModel {
    /// fldigi RX channel health (provider for popover row + menu bar icon).
    /// Green means "nobody has to do anything": watching, importing, waiting
    /// for the first QSO and RUMlogNG down are all healthy here — the target
    /// state lives in the header row and in `rumlogHealth`.
    var channelHealth: ChannelHealth {
        switch state {
        case .disabled:
            return .off(.fldigiRX)
        case .watching, .awaitingPermission:
            // The permission hold is a TARGET problem — it surfaces red on
            // `rumlogHealth` (popover header, RUMlogNG page, icon), not on
            // the receive channel: the row reads "watching" like a healthy
            // stretch, the pendings show in the stats (decision
            // 30.12.2026).
            return .healthy(.fldigiRX, stateText: "watching",
                            statsText: fldigiStats, statsFailedText: fldigiFailedSuffix)
        case .error:
            return ChannelHealth(id: .fldigiRX, severity: .attention,
                                 stateText: "error", detailText: lastError,
                                 statsText: fldigiStats, statsFailedText: fldigiFailedSuffix)
        case .watching:
            return .healthy(.fldigiRX, stateText: "watching",
                            statsText: fldigiStats, statsFailedText: fldigiFailedSuffix)
        case .importing:
            return .healthy(.fldigiRX, stateText: "importing",
                            statsText: fldigiStats, statsFailedText: fldigiFailedSuffix)
        case .rumlogNotRunning:
            return .healthy(.fldigiRX, stateText: "RUMlog down",
                            statsText: fldigiStats, statsFailedText: fldigiFailedSuffix)
        case .idle, .waitingForSource:
            return .healthy(.fldigiRX, stateText: "waiting",
                            statsText: fldigiStats, statsFailedText: fldigiFailedSuffix)
        }
    }

    private var fldigiStats: String {
        "\(pendingCount) pending · \(importedCount) imported"
    }

    private var fldigiFailedSuffix: String? {
        failedCount > 0 ? " · \(failedCount) failed" : nil
    }

    /// RUMlogNG target health. The target is infrastructure, not a channel:
    /// it has no enabled state and never makes the icon green (otherwise the
    /// icon could never be gray) — it raises attention while RUMlogNG is not
    /// running ("start RUMlogNG") AND while the Automation permission is
    /// missing ("allow the Bridge", 30.12.2026 — the hold used to light the
    /// fldigi row red instead).
    var rumlogHealth: ChannelHealth {
        if !rumlogRunning {
            return ChannelHealth(id: .rumlogTarget, severity: .attention, stateText: "down",
                                 detailText: "RUMlogNG is not running — start it to import",
                                 statsText: nil, statsFailedText: nil)
        }
        if rumlogAutomationGranted == .some(false) {
            return ChannelHealth(id: .rumlogTarget, severity: .attention, stateText: "permission",
                                 detailText: "Automation permission missing — allow PT7MS Bridge to control RUMlogNG (Target: RUMlogNG page)",
                                 statsText: nil, statsFailedText: nil)
        }
        return ChannelHealth(id: .rumlogTarget, severity: .off, stateText: "up",
                             detailText: nil, statsText: nil, statsFailedText: nil)
    }
}

// MARK: - Health providers (fan-out route)

extension FanoutStatusModel {
    /// N1MM UDP row: the engine reports `.disabled` whenever `udpEnabled` is
    /// off, so the state alone decides between "off" (gray, no stats) and
    /// up. The uploaded aggregate spans the active TX targets (qrz.com
    /// always; clublog when enabled) — per-target detail lives in the TX
    /// rows.
    func udpHealth(clublogEnabled: Bool) -> ChannelHealth {
        switch state {
        case .disabled:
            return .off(.n1mmUDP)
        case .listening:
            // "receiving" whenever the listener is up — the status pages
            // use the same word (UdpStatusTab/AdifUdpStatusSection).
            // Whether the logger currently sends is not the bridge's
            // state to report: no broadcast yet is ambiguous (no QSO
            // logged vs. the logger not sending) — the status tab
            // carries the diagnostic hint, not a red state.
            return .healthy(.n1mmUDP, stateText: "receiving", statsText: udpStats(clublogEnabled: clublogEnabled),
                            statsFailedText: udpFailedSuffix(clublogEnabled: clublogEnabled))
        case .failed:
            return ChannelHealth(id: .n1mmUDP, severity: .attention,
                                 stateText: "error", detailText: lastError,
                                 statsText: udpStats(clublogEnabled: clublogEnabled),
                                 statsFailedText: nil)
        }
    }

    private func udpStats(clublogEnabled: Bool) -> String {
        "\(receivedCount) received · \(uploadedTotal(clublogEnabled: clublogEnabled)) uploaded"
    }

    private func uploadedTotal(clublogEnabled: Bool) -> Int {
        uploadedCount + (clublogEnabled ? clublogUploadedCount : 0)
    }

    private func udpFailedSuffix(clublogEnabled: Bool) -> String? {
        let failed = failedCount + (clublogEnabled ? clublogFailedCount : 0)
        return failed > 0 ? " · \(failed) failed" : nil
    }

    /// qrz.com channel health, driven by the settings opt-in. An auth hold
    /// (missing/invalid key) is attention and shown here: the menu bar icon
    /// already turns red for it, and a green row under a red icon would be
    /// misleading (decision 22.12.2026). A rival-uploader conflict (QSO
    /// Upload Utility running) is attention too (decision 24.12.2026).
    func qrzHealth(enabled: Bool, conflict: Bool = false) -> ChannelHealth {
        guard enabled else { return .off(.qrzTX) }
        if conflict {
            return ChannelHealth(id: .qrzTX, severity: .attention,
                                 stateText: "conflict",
                                 detailText: "QSO Upload Utility is running — quit it (TX → qrz.com → Settings)",
                                 statsText: qrzStats, statsFailedText: qrzFailedSuffix)
        }
        if qrzAuthHalted {
            return ChannelHealth(id: .qrzTX, severity: .attention,
                                 stateText: "auth hold",
                                 detailText: "Check the qrz.com API key (TX → qrz.com → Settings)",
                                 statsText: qrzStats, statsFailedText: qrzFailedSuffix)
        }
        return .healthy(.qrzTX, stateText: "up", statsText: qrzStats,
                        statsFailedText: qrzFailedSuffix)
    }

    private var qrzStats: String {
        "\(pendingCount) pending · \(uploadedCount) uploaded"
    }

    private var qrzFailedSuffix: String? {
        failedCount > 0 ? " · \(failedCount) failed" : nil
    }

    /// clublog channel health, driven by the settings opt-in. An auth hold
    /// (missing/invalid token) is attention and shown here, mirroring
    /// qrz.com. A rival-uploader conflict (QSO Upload Utility running) is
    /// attention too (decision 24.12.2026).
    func clublogHealth(enabled: Bool, conflict: Bool = false) -> ChannelHealth {
        guard enabled else { return .off(.clublogTX) }
        if conflict {
            return ChannelHealth(id: .clublogTX, severity: .attention,
                                 stateText: "conflict",
                                 detailText: "QSO Upload Utility is running — quit it (TX → Clublog → Settings)",
                                 statsText: clublogStats, statsFailedText: clublogFailedSuffix)
        }
        if clublogAuthHalted {
            return ChannelHealth(id: .clublogTX, severity: .attention,
                                 stateText: "auth hold",
                                 detailText: "Check the Clublog API token (TX → Clublog → Settings)",
                                 statsText: clublogStats, statsFailedText: clublogFailedSuffix)
        }
        return .healthy(.clublogTX, stateText: "up", statsText: clublogStats,
                        statsFailedText: clublogFailedSuffix)
    }

    private var clublogStats: String {
        "\(clublogPendingCount) pending · \(clublogUploadedCount) uploaded"
    }

    private var clublogFailedSuffix: String? {
        clublogFailedCount > 0 ? " · \(clublogFailedCount) failed" : nil
    }
}
