import SwiftUI

/// Routing page (design doc "Routing-Visualisierung"): the full route at
/// a glance as a Z-flow — RX sources left (fldigi, File In, N1MM UDP,
/// UDP In), RUMlogNG as the SSOT hub in the center, cloud targets right:
/// fldigi ─▶ RUMlogNG ─▶ (UDP broadcast) ─▶ N1MM UDP ─▶ qrz.com /
/// clublog. The UDP In node's edges follow its live mode (Observe: none
/// — log only; Ingest: ─▶ RUMlogNG; Routing: ─▶ the clouds directly,
/// hub bypassed) and its card carries the mode badge. The File In node
/// sits directly below fldigi, active once a file is loaded; its edges
/// follow the role too (Ingest: ─▶ RUMlogNG; Compare: ─▶ qrz.com only —
/// Clublog follows with its query endpoint — bowing below the hub card,
/// the bypass is by design). RUMlogNG has the dual role (TX target of
/// the ingest, source of the broadcast) — the hub position shows both.
/// Edges carry activity and health: gray when either endpoint is off,
/// otherwise the worse endpoint severity — fed from the ChannelHealth
/// providers, no second color mapping. The topology is fixed, so node
/// positions are derived from the view size; no layout algorithm.
struct RoutingView: View {
    @Binding var selection: SidebarItem?
    @EnvironmentObject private var status: StatusModel
    @EnvironmentObject private var fanout: FanoutStatusModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var conflict: QsoUploadUtilityMonitor

    var body: some View {
        VStack(spacing: 16) {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                // Z-flow positions: the RX column left (fldigi, File In,
                // N1MM UDP, UDP In — all inputs to the bridge), the hub center,
                // the targets right. The broadcast edge (hub → N1MM UDP) reads
                // backwards by design — the arrow carries the direction.
                let fldigiPos = CGPoint(x: w * 0.14, y: h * 0.12)
                let fileInPos = CGPoint(x: w * 0.14, y: h * 0.36)
                let udpPos = CGPoint(x: w * 0.14, y: h * 0.62)
                let udpInPos = CGPoint(x: w * 0.14, y: h * 0.86)
                let rumlogPos = CGPoint(x: w * 0.50, y: h * 0.30)
                let qrzPos = CGPoint(x: w * 0.86, y: h * 0.35)
                let clublogPos = CGPoint(x: w * 0.86, y: h * 0.75)

                let fldigi = status.channelHealth
                let fileIn = fanout.fileInHealth(
                    watchfolderEnabled: settings.settings.fileInWatchfolderEnabled)
                let fileInRole = settings.settings.fileInRole
                let udpIn = fanout.adifUdpHealth()
                let udpInRole = settings.settings.adifUdpRole
                let udp = fanout.udpHealth(clublogEnabled: settings.settings.clublogEnabled)
                let qrz = fanout.qrzHealth(enabled: settings.settings.qrzEnabled,
                                            conflict: conflict.isRunning)
                let clublog = fanout.clublogHealth(enabled: settings.settings.clublogEnabled,
                                                   conflict: conflict.isRunning)
                // The hub node mirrors the target health: up (green dot),
                // down or missing Automation permission (red dot). stateText
                // comes from `rumlogHealth` so the wording matches the
                // popover header ("up = .off" in the provider serves the
                // icon resolver; the node maps off → healthy for its dot).
                let rumlogProvider = status.rumlogHealth
                let permissionMissing = status.rumlogAutomationGranted == .some(false)
                let rumlog = ChannelHealth(id: .rumlogTarget,
                                            severity: rumlogProvider.severity == .attention
                                                ? .attention : .healthy,
                                            stateText: rumlogProvider.stateText,
                                            detailText: nil, statsText: nil, statsFailedText: nil)

                ZStack {
                    // Edges first — the node cards draw on top.
                    RoutingEdge(from: fldigiPos, to: rumlogPos,
                                color: ChannelSeverity.ingestEdgeSeverity(
                                    source: fldigi.severity,
                                    targetRunning: status.rumlogRunning,
                                    permissionMissing: permissionMissing).dotColor)
                    RoutingEdge(from: rumlogPos, to: udpPos,
                                color: ChannelSeverity.broadcastEdgeSeverity(
                                    channel: udp.severity,
                                    sourceRunning: status.rumlogRunning).dotColor)
                    RoutingEdge(from: udpPos, to: qrzPos,
                                color: ChannelSeverity.fanoutEdgeSeverity(
                                    channel: udp.severity, target: qrz.severity).dotColor)
                    RoutingEdge(from: udpPos, to: clublogPos,
                                color: ChannelSeverity.fanoutEdgeSeverity(
                                    channel: udp.severity, target: clublog.severity).dotColor)

                    // UDP In edges follow the live mode (design doc
                    // "UDP-Listener-Rollen"): Observe = none (log only),
                    // Ingest = into the hub, Routing = straight to the clouds.
                    if udpInRole == .ingest {
                        RoutingEdge(from: udpInPos, to: rumlogPos,
                                    color: ChannelSeverity.ingestEdgeSeverity(
                                        source: udpIn.severity,
                                        targetRunning: status.rumlogRunning,
                                        permissionMissing: permissionMissing).dotColor)
                    }
                    if udpInRole == .routing {
                        RoutingEdge(from: udpInPos, to: qrzPos,
                                    color: ChannelSeverity.fanoutEdgeSeverity(
                                        channel: udpIn.severity, target: qrz.severity).dotColor)
                        RoutingEdge(from: udpInPos, to: clublogPos,
                                    color: ChannelSeverity.fanoutEdgeSeverity(
                                        channel: udpIn.severity, target: clublog.severity).dotColor)
                    }

                    // File In edges follow the live role (design doc
                    // "ADIF-Rollen"): Ingest = into the hub like fldigi;
                    // Compare = straight to the logbooks that can be
                    // checked — qrz.com today, Clublog follows with its
                    // query endpoint. The Compare edge bows below the hub
                    // card: it bypasses RUMlogNG by design, and the arc
                    // keeps it off the hub card.
                    if fileInRole == .ingest {
                        RoutingEdge(from: fileInPos, to: rumlogPos,
                                    color: ChannelSeverity.ingestEdgeSeverity(
                                        source: fileIn.severity,
                                        targetRunning: status.rumlogRunning,
                                        permissionMissing: permissionMissing).dotColor)
                    }
                    if fileInRole == .compare {
                        RoutingEdge(from: fileInPos, to: qrzPos,
                                    color: ChannelSeverity.fanoutEdgeSeverity(
                                        channel: fileIn.severity, target: qrz.severity).dotColor,
                                    bow: 60)
                    }

                    Text("RX")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .position(x: w * 0.14, y: 12)
                    Text("TX")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .position(x: w * 0.86, y: 12)

                    RoutingNode(health: fldigi,
                                action: { selection = .fldigi }).position(fldigiPos)
                    RoutingNode(health: fileIn, badge: fileInRole.shortLabel,
                                action: { selection = .fileRX }).position(fileInPos)
                    RoutingNode(health: udpIn, badge: udpInRole.shortLabel,
                                action: { selection = .adifUdp }).position(udpInPos)
                    RoutingNode(health: rumlog,
                                action: { selection = .rumlogNG }).position(rumlogPos)
                    RoutingNode(health: udp,
                                action: { selection = .udpN1MM }).position(udpPos)
                    RoutingNode(health: qrz,
                                action: { selection = .qrz }).position(qrzPos)
                    RoutingNode(health: clublog,
                                action: { selection = .clublog }).position(clublogPos)
                }
            }
            legend
            Text("RUMlogNG is the QSO single source of truth (SSOT) — the fan-out routes mirror what the source logger broadcasts.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .navigationTitle("Routing")
    }

    private var legend: some View {
        HStack(spacing: 16) {
            Label("active & healthy", systemImage: "circle.fill")
                .foregroundStyle(.green)
            Label("needs action", systemImage: "circle.fill")
                .foregroundStyle(.red)
            Label("route off", systemImage: "circle.fill")
                .foregroundStyle(.gray)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One node card: dot, name, state text — plus an optional role badge
/// (the UDP In node shows its live mode). Clickable: the card opens the
/// channel's page (hover shows the pointing-hand cursor).
private struct RoutingNode: View {
    let health: ChannelHealth
    var badge: String? = nil
    var action: (() -> Void)? = nil
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 4) {
            Circle()
                .fill(health.severity.dotColor)
                .frame(width: 10, height: 10)
            Text(health.id.displayName)
                .font(.callout.weight(.medium))
            Text(health.stateText)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let badge {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovering ? Color.accentColor.opacity(0.08)
                                 : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isHovering ? Color.accentColor.opacity(0.6)
                                         : Color(nsColor: .separatorColor),
                              lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { action?() }
        .onHover { hovering in
            // The cards are the navigation — hover brightens fill and border
            // so the click affordance is visible, not just the cursor.
            isHovering = hovering
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}

/// One edge between two node centers: a curved line with an arrow head
/// docking at the target card. The endpoints are shortened along the
/// edge direction so the line starts and ends at the card borders.
private struct RoutingEdge: View {
    let from: CGPoint
    let to: CGPoint
    let color: Color
    /// Perpendicular control-point offset: a gentle bow keeps overlapping
    /// edges distinguishable; a larger bow routes an edge past a card it
    /// must not touch (the File-In Compare edge arcs below the hub).
    var bow: CGFloat = 14

    var body: some View {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = max(sqrt(dx * dx + dy * dy), 0.001)
        let ux = dx / length
        let uy = dy / length
        // Docking distance from the node centers: cards are wider than
        // tall, so horizontal edges keep more distance than vertical ones.
        let inset: CGFloat = abs(ux) > abs(uy) ? 58 : 36
        let start = CGPoint(x: from.x + ux * inset, y: from.y + uy * inset)
        let arrowTip = CGPoint(x: to.x - ux * inset, y: to.y - uy * inset)
        let lineEnd = CGPoint(x: arrowTip.x - ux * 10, y: arrowTip.y - uy * 10)
        // The bow is perpendicular to the direction.
        let control = CGPoint(x: (start.x + lineEnd.x) / 2 - uy * bow,
                               y: (start.y + lineEnd.y) / 2 + ux * bow)
        ZStack {
            EdgeCurve(from: start, to: lineEnd, control: control)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            ArrowHead(tip: arrowTip, control: control)
                .fill(color)
        }
    }
}

/// The curved connection between two nodes.
private struct EdgeCurve: Shape {
    let from: CGPoint
    let to: CGPoint
    let control: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: from)
        path.addQuadCurve(to: to, control: control)
        return path
    }
}

/// Arrow head at the edge's target end, pointing along the curve's exit
/// direction (tip minus control point).
private struct ArrowHead: Shape {
    let tip: CGPoint
    let control: CGPoint

    func path(in rect: CGRect) -> Path {
        let dx = tip.x - control.x
        let dy = tip.y - control.y
        let angle = atan2(dy, dx)
        let length: CGFloat = 9
        let halfWidth: CGFloat = 4.5
        let back = CGPoint(x: tip.x - length * cos(angle),
                            y: tip.y - length * sin(angle))
        let perpendicular = angle + .pi / 2
        let base1 = CGPoint(x: back.x + halfWidth * cos(perpendicular),
                            y: back.y + halfWidth * sin(perpendicular))
        let base2 = CGPoint(x: back.x - halfWidth * cos(perpendicular),
                            y: back.y - halfWidth * sin(perpendicular))
        var path = Path()
        path.move(to: tip)
        path.addLine(to: base1)
        path.addLine(to: base2)
        path.closeSubpath()
        return path
    }
}
