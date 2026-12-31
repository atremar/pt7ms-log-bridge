import Foundation

/// Identifier of a health-reporting channel. A new channel adds a case plus
/// its provider (computed property on its status model) — the popover row
/// and the menu bar icon stay untouched renderers.
enum ChannelID: Hashable {
    case fldigiRX
    case n1mmUDP
    case adifUdpRX
    case fileRX
    case qrzTX
    case clublogTX
    case rumlogTarget

    /// Display name in UI surfaces (popover rows).
    var displayName: String {
        switch self {
        case .fldigiRX: return "fldigi"
        case .n1mmUDP: return "N1MM UDP"
        case .adifUdpRX: return "UDP In"
        case .fileRX: return "File In"
        case .qrzTX: return "qrz.com"
        case .clublogTX: return "Clublog"
        case .rumlogTarget: return "RUMlogNG"
        }
    }
}

/// Severity in the shared three-color channel language (design doc): green =
/// enabled and working (waiting included — nobody has to do anything), red =
/// needs action, gray = off. Ordered so the menu bar icon can take the
/// maximum across all channels (attention > healthy > off).
enum ChannelSeverity: Comparable {
    case off
    case healthy
    case attention
}

/// One channel's health as reported by the channel itself (design doc
/// "Channel-Health-Protokoll"): popover row and menu bar icon are pure
/// renderers, the icon resolver is a plain max() over severities. Engines
/// stay owners of their logic — no central error service.
struct ChannelHealth: Equatable {
    let id: ChannelID
    let severity: ChannelSeverity
    /// Short state text ("watching", "up", "off", …); the nuances live here,
    /// not in the severity.
    let stateText: String
    /// Red detail/action line below the row — mandatory for `.attention`
    /// (attention without an action text is a bug). Exception: the fldigi
    /// permission badge renders its own action button in the pane.
    let detailText: String?
    /// Inline counters; nil hides them (off channels show no stats).
    let statsText: String?
    /// Red suffix appended to the stats (e.g. " · 2 failed").
    let statsFailedText: String?

    /// Healthy channel with counters, no detail line.
    static func healthy(_ id: ChannelID, stateText: String,
                        statsText: String? = nil, statsFailedText: String? = nil) -> ChannelHealth {
        ChannelHealth(id: id, severity: .healthy, stateText: stateText,
                      detailText: nil, statsText: statsText, statsFailedText: statsFailedText)
    }

    /// Off channel: gray, "off", no counters.
    static func off(_ id: ChannelID) -> ChannelHealth {
        ChannelHealth(id: id, severity: .off, stateText: "off",
                      detailText: nil, statsText: nil, statsFailedText: nil)
    }
}

// MARK: - Routing edge severity (routing page)

extension ChannelSeverity {
    /// Severity of the ingest edge (fldigi → RUMlogNG, routing page):
    /// gray when the source is off; otherwise the source severity, red
    /// when RUMlogNG is down OR the Automation permission is missing
    /// (30.12.2026 — the hold blocks every ingest route: the edge is red
    /// even though both endpoints are up). The target's own provider
    /// reports "up" as `.off` — that mapping serves the menu bar icon
    /// resolver, not edges.
    static func ingestEdgeSeverity(source: ChannelSeverity,
                                    targetRunning: Bool,
                                    permissionMissing: Bool = false) -> ChannelSeverity {
        guard source != .off else { return .off }
        if !targetRunning || permissionMissing { return .attention }
        return source
    }

    /// Severity of a fan-out edge (N1MM UDP → cloud target, routing
    /// page): gray when either endpoint is off, otherwise the worse of
    /// the two.
    static func fanoutEdgeSeverity(channel: ChannelSeverity,
                                    target: ChannelSeverity) -> ChannelSeverity {
        if channel == .off || target == .off { return .off }
        return max(channel, target)
    }

    /// Severity of the broadcast edge (RUMlogNG → N1MM UDP listener,
    /// routing page): gray when the listener is off; otherwise the
    /// channel severity, red when RUMlogNG is down (no broadcasts — the
    /// source is missing).
    static func broadcastEdgeSeverity(channel: ChannelSeverity,
                                     sourceRunning: Bool) -> ChannelSeverity {
        guard channel != .off else { return .off }
        return sourceRunning ? channel : .attention
    }
}
