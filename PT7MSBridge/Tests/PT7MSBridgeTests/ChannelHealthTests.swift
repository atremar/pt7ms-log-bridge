import SwiftUI
import XCTest
@testable import PT7MSBridge

/// Channel-health provider and menu bar icon tests (ChannelHealth.swift,
/// ChannelRow.swift providers, MenuBarSignal assembly). Assertions target
/// `severity` — the color mapping lives in the renderer only.
@MainActor
final class ChannelHealthTests: XCTestCase {

    // MARK: - fldigi RX (StatusModel.channelHealth)

    func testFldigiWatchingIsHealthyWithStats() {
        let model = StatusModel()
        model.state = .watching
        model.rumlogRunning = true
        let health = model.channelHealth
        XCTAssertEqual(health.id, .fldigiRX)
        XCTAssertEqual(health.stateText, "watching")
        XCTAssertEqual(health.severity, .healthy)
        XCTAssertEqual(health.statsText, "0 pending · 0 imported")
        XCTAssertNil(health.statsFailedText)
        XCTAssertNil(health.detailText)
    }

    func testFldigiWatchingIsHealthyEvenWhenRumlogIsDown() {
        let model = StatusModel()
        model.state = .watching
        model.rumlogRunning = false
        XCTAssertEqual(model.channelHealth.severity, .healthy)
        XCTAssertEqual(model.channelHealth.stateText, "watching")
    }

    func testFldigiErrorCarriesDetailAndFailedSuffix() {
        let model = StatusModel()
        model.state = .error
        model.lastError = "Import failed"
        model.failedCount = 2
        let health = model.channelHealth
        XCTAssertEqual(health.stateText, "error")
        XCTAssertEqual(health.severity, .attention)
        XCTAssertEqual(health.detailText, "Import failed")
        XCTAssertEqual(health.statsFailedText, " · 2 failed")
    }

    func testFldigiWaitingIsHealthy() {
        let model = StatusModel()
        model.state = .waitingForSource
        XCTAssertEqual(model.channelHealth.stateText, "waiting")
        XCTAssertEqual(model.channelHealth.severity, .healthy)
    }

    func testFldigiRumlogNotRunningIsHealthy() {
        let model = StatusModel()
        model.state = .rumlogNotRunning
        XCTAssertEqual(model.channelHealth.stateText, "RUMlog down")
        XCTAssertEqual(model.channelHealth.severity, .healthy)
    }

    func testFldigiAwaitingPermissionIsHealthyOnTheChannel() {
        let model = StatusModel()
        model.state = .awaitingPermission
        let health = model.channelHealth
        // The permission hold belongs to the target (rumlogHealth carries
        // the red); the receive channel is healthy and watching — popover
        // row, routing node and status tab all read "watching" (decision
        // 30.12.2026).
        XCTAssertEqual(health.stateText, "watching")
        XCTAssertEqual(health.severity, .healthy)
        XCTAssertNil(health.detailText)
    }

    func testFldigiDisabledIsOffWithoutStats() {
        let model = StatusModel()
        model.apply(.disabled)
        let health = model.channelHealth
        XCTAssertEqual(health.stateText, "off")
        XCTAssertEqual(health.severity, .off)
        XCTAssertNil(health.statsText)
        XCTAssertNil(health.detailText)
    }

    // MARK: - RUMlogNG target (StatusModel.rumlogHealth)

    func testRumlogTargetUpIsOffNeverGreen() {
        let model = StatusModel()
        model.rumlogRunning = true
        let health = model.rumlogHealth
        XCTAssertEqual(health.id, .rumlogTarget)
        XCTAssertEqual(health.stateText, "up")
        XCTAssertEqual(health.severity, .off)
    }

    func testRumlogTargetDownIsAttentionWithActionText() {
        let model = StatusModel()
        model.rumlogRunning = false
        let health = model.rumlogHealth
        XCTAssertEqual(health.severity, .attention)
        XCTAssertEqual(health.stateText, "down")
        XCTAssertNotNil(health.detailText)
    }

    func testRumlogTargetPermissionMissingIsAttention() {
        let model = StatusModel()
        model.rumlogRunning = true
        model.rumlogAutomationGranted = false
        let health = model.rumlogHealth
        XCTAssertEqual(health.severity, .attention)
        XCTAssertEqual(health.stateText, "permission")
        XCTAssertNotNil(health.detailText)
    }

    func testRumlogTargetPermissionGrantedIsOff() {
        let model = StatusModel()
        model.rumlogRunning = true
        model.rumlogAutomationGranted = true
        XCTAssertEqual(model.rumlogHealth.severity, .off)
        XCTAssertEqual(model.rumlogHealth.stateText, "up")
        // Probing (nil) stays off — no red alarm while the probe runs.
        model.rumlogAutomationGranted = nil
        XCTAssertEqual(model.rumlogHealth.severity, .off)
    }

    // MARK: - N1MM UDP (FanoutStatusModel.udpHealth)

    func testUdpDisabledIsOffWithoutStats() {
        let model = FanoutStatusModel()
        model.state = .disabled
        let health = model.udpHealth(clublogEnabled: false)
        XCTAssertEqual(health.id, .n1mmUDP)
        XCTAssertEqual(health.stateText, "off")
        XCTAssertEqual(health.severity, .off)
        XCTAssertNil(health.statsText)
        XCTAssertNil(health.detailText)
    }

    /// Seeds the model's per-target counters via the registry-shaped API
    /// (the qrz/clublog accessors are read-only now).
    private func seed(_ model: FanoutStatusModel,
                      qrz: FanoutEngine.TargetCounts = FanoutEngine.TargetCounts(),
                      clublog: FanoutEngine.TargetCounts = FanoutEngine.TargetCounts(),
                      received: Int = 0) {
        model.updateCounts(received: received,
                           counts: ["qrz": qrz, "clublog": clublog],
                           entries: [])
    }

    func testUdpListeningIsHealthyWithStats() {
        let model = FanoutStatusModel()
        model.state = .listening
        seed(model, qrz: .init(uploaded: 2), received: 3)
        let health = model.udpHealth(clublogEnabled: false)
        // Broadcasts arrived: the route is proven.
        XCTAssertEqual(health.stateText, "receiving")
        XCTAssertEqual(health.severity, .healthy)
        XCTAssertEqual(health.statsText, "3 received · 2 uploaded")
        XCTAssertNil(health.detailText)
    }

    func testUdpListeningShowsReceiving() {
        // Bound listener: "receiving" — regardless of whether a broadcast
        // has arrived since launch (29.12.2026: the waiting/receiving
        // nuance is retired; whether the logger currently sends is not
        // the bridge's state to report, and the status pages already
        // used the same word).
        let model = FanoutStatusModel()
        model.state = .listening
        let health = model.udpHealth(clublogEnabled: false)
        XCTAssertEqual(health.stateText, "receiving")
        XCTAssertEqual(health.severity, .healthy)
    }

    func testUdpStatsAggregateActiveTargets() {
        let model = FanoutStatusModel()
        model.state = .listening
        seed(model,
             qrz: .init(uploaded: 2, failed: 1),
             clublog: .init(uploaded: 4, failed: 2),
             received: 3)
        // clublog active: both targets aggregate.
        let both = model.udpHealth(clublogEnabled: true)
        XCTAssertEqual(both.statsText, "3 received · 6 uploaded")
        XCTAssertEqual(both.statsFailedText, " · 3 failed")
        // clublog off: only qrz.com counts.
        let qrzOnly = model.udpHealth(clublogEnabled: false)
        XCTAssertEqual(qrzOnly.statsText, "3 received · 2 uploaded")
        XCTAssertEqual(qrzOnly.statsFailedText, " · 1 failed")
    }

    func testUdpFailedCarriesLastError() {
        let model = FanoutStatusModel()
        model.state = .failed
        model.lastError = "Port busy"
        let health = model.udpHealth(clublogEnabled: false)
        XCTAssertEqual(health.stateText, "error")
        XCTAssertEqual(health.severity, .attention)
        XCTAssertEqual(health.detailText, "Port busy")
        XCTAssertEqual(health.statsText, "0 received · 0 uploaded")
    }

    // MARK: - qrz.com (FanoutStatusModel.qrzHealth)

    func testQrzDisabledIsOffWithoutStats() {
        let model = FanoutStatusModel()
        let health = model.qrzHealth(enabled: false)
        XCTAssertEqual(health.stateText, "off")
        XCTAssertEqual(health.severity, .off)
        XCTAssertNil(health.statsText)
    }

    func testQrzEnabledIsHealthyWithStatsAndFailedSuffix() {
        let model = FanoutStatusModel()
        seed(model, qrz: .init(pending: 1, uploaded: 4, failed: 1))
        let health = model.qrzHealth(enabled: true)
        XCTAssertEqual(health.stateText, "up")
        XCTAssertEqual(health.severity, .healthy)
        XCTAssertEqual(health.statsText, "1 pending · 4 uploaded")
        XCTAssertEqual(health.statsFailedText, " · 1 failed")
        XCTAssertNil(health.detailText)
    }

    func testQrzAuthHoldIsAttentionWithActionText() {
        let model = FanoutStatusModel()
        model.setAuthHalted("qrz", true)
        seed(model, qrz: .init(pending: 3))
        let health = model.qrzHealth(enabled: true)
        XCTAssertEqual(health.stateText, "auth hold")
        XCTAssertEqual(health.severity, .attention)
        XCTAssertNotNil(health.detailText)
        XCTAssertEqual(health.statsText, "3 pending · 0 uploaded")
    }

    // MARK: - clublog (FanoutStatusModel.clublogHealth)

    func testClublogDisabledIsOffWithoutStats() {
        let model = FanoutStatusModel()
        let health = model.clublogHealth(enabled: false)
        XCTAssertEqual(health.id, .clublogTX)
        XCTAssertEqual(health.stateText, "off")
        XCTAssertEqual(health.severity, .off)
        XCTAssertNil(health.statsText)
    }

    func testClublogEnabledIsHealthyWithStatsAndFailedSuffix() {
        let model = FanoutStatusModel()
        seed(model, clublog: .init(pending: 2, uploaded: 5, failed: 1))
        let health = model.clublogHealth(enabled: true)
        XCTAssertEqual(health.stateText, "up")
        XCTAssertEqual(health.severity, .healthy)
        XCTAssertEqual(health.statsText, "2 pending · 5 uploaded")
        XCTAssertEqual(health.statsFailedText, " · 1 failed")
        XCTAssertNil(health.detailText)
    }

    func testClublogAuthHoldIsAttentionWithActionText() {
        let model = FanoutStatusModel()
        model.setAuthHalted("clublog", true)
        seed(model, clublog: .init(pending: 1))
        let health = model.clublogHealth(enabled: true)
        XCTAssertEqual(health.stateText, "auth hold")
        XCTAssertEqual(health.severity, .attention)
        XCTAssertNotNil(health.detailText)
        XCTAssertEqual(health.statsText, "1 pending · 0 uploaded")
    }

    // MARK: - Routing edge severity (routing page)

    func testIngestEdgeSeverity() {
        // Source off: route inactive (gray), regardless of the target.
        XCTAssertEqual(ChannelSeverity.ingestEdgeSeverity(source: .off, targetRunning: true), .off)
        XCTAssertEqual(ChannelSeverity.ingestEdgeSeverity(source: .off, targetRunning: false), .off)
        // Source active, RUMlogNG running: the source severity carries.
        XCTAssertEqual(ChannelSeverity.ingestEdgeSeverity(source: .healthy, targetRunning: true), .healthy)
        XCTAssertEqual(ChannelSeverity.ingestEdgeSeverity(source: .attention, targetRunning: true), .attention)
        // RUMlogNG down: the route needs action (red).
        XCTAssertEqual(ChannelSeverity.ingestEdgeSeverity(source: .healthy, targetRunning: false), .attention)
        // Permission missing: the route is blocked (red) even though both
        // endpoints are up.
        XCTAssertEqual(ChannelSeverity.ingestEdgeSeverity(source: .healthy, targetRunning: true, permissionMissing: true), .attention)
        XCTAssertEqual(ChannelSeverity.ingestEdgeSeverity(source: .attention, targetRunning: true, permissionMissing: true), .attention)
        // A gray source stays gray regardless of the permission.
        XCTAssertEqual(ChannelSeverity.ingestEdgeSeverity(source: .off, targetRunning: true, permissionMissing: true), .off)
    }

    func testFanoutEdgeSeverity() {
        // Either endpoint off: route inactive (gray).
        XCTAssertEqual(ChannelSeverity.fanoutEdgeSeverity(channel: .off, target: .healthy), .off)
        XCTAssertEqual(ChannelSeverity.fanoutEdgeSeverity(channel: .healthy, target: .off), .off)
        XCTAssertEqual(ChannelSeverity.fanoutEdgeSeverity(channel: .off, target: .off), .off)
        // Both active: the worse endpoint severity.
        XCTAssertEqual(ChannelSeverity.fanoutEdgeSeverity(channel: .healthy, target: .healthy), .healthy)
        XCTAssertEqual(ChannelSeverity.fanoutEdgeSeverity(channel: .healthy, target: .attention), .attention)
        XCTAssertEqual(ChannelSeverity.fanoutEdgeSeverity(channel: .attention, target: .healthy), .attention)
    }

    func testBroadcastEdgeSeverity() {
        // Listener off: route inactive (gray), regardless of RUMlogNG.
        XCTAssertEqual(ChannelSeverity.broadcastEdgeSeverity(channel: .off, sourceRunning: true), .off)
        XCTAssertEqual(ChannelSeverity.broadcastEdgeSeverity(channel: .off, sourceRunning: false), .off)
        // Listener active, RUMlogNG running: the channel severity carries.
        XCTAssertEqual(ChannelSeverity.broadcastEdgeSeverity(channel: .healthy, sourceRunning: true), .healthy)
        XCTAssertEqual(ChannelSeverity.broadcastEdgeSeverity(channel: .attention, sourceRunning: true), .attention)
        // RUMlogNG down: no broadcasts — the route needs action (red).
        XCTAssertEqual(ChannelSeverity.broadcastEdgeSeverity(channel: .healthy, sourceRunning: false), .attention)
    }

    // MARK: - Resolver (pure max over severities)

    func testResolverAttentionWins() {
        let healths = [
            ChannelHealth.healthy(.fldigiRX, stateText: "watching"),
            ChannelHealth(id: .n1mmUDP, severity: .attention, stateText: "error",
                          detailText: "x", statsText: nil, statsFailedText: nil),
        ]
        XCTAssertEqual(MenuBarSignal.resolve(healths: healths), .attention)
    }

    func testResolverHealthyWithoutAttentionIsUp() {
        let healths = [
            ChannelHealth.off(.qrzTX),
            ChannelHealth.healthy(.fldigiRX, stateText: "watching"),
        ]
        XCTAssertEqual(MenuBarSignal.resolve(healths: healths), .up)
    }

    func testResolverAllOffIsOff() {
        let healths = [ChannelHealth.off(.fldigiRX), ChannelHealth.off(.n1mmUDP)]
        XCTAssertEqual(MenuBarSignal.resolve(healths: healths), .off)
    }

    func testResolverEmptyIsOff() {
        XCTAssertEqual(MenuBarSignal.resolve(healths: []), .off)
    }

    // MARK: - Assembly (currentHealths)

    func testAssemblyAllDisabledAndRumlogUpIsOff() {
        let status = StatusModel()
        status.state = .disabled
        status.rumlogRunning = true
        let healths = MenuBarSignal.currentHealths(
            status: status, fanout: FanoutStatusModel(),
            qrzEnabled: false, clublogEnabled: false)
        XCTAssertEqual(MenuBarSignal.resolve(healths: healths), .off)
    }

    func testAssemblyRumlogDownNeedsAction() {
        let status = StatusModel()
        status.state = .disabled
        status.rumlogRunning = false
        let healths = MenuBarSignal.currentHealths(
            status: status, fanout: FanoutStatusModel(),
            qrzEnabled: false, clublogEnabled: false)
        XCTAssertEqual(MenuBarSignal.resolve(healths: healths), .attention)
    }

    func testAssemblyFldigiWaitingIsUp() {
        let status = StatusModel()
        status.state = .waitingForSource
        status.rumlogRunning = true
        let healths = MenuBarSignal.currentHealths(
            status: status, fanout: FanoutStatusModel(),
            qrzEnabled: false, clublogEnabled: false)
        XCTAssertEqual(MenuBarSignal.resolve(healths: healths), .up)
    }

    func testAssemblyUdpListenerFailedNeedsAction() {
        let status = StatusModel()
        status.state = .watching
        status.rumlogRunning = true
        let fanout = FanoutStatusModel()
        fanout.state = .failed
        let healths = MenuBarSignal.currentHealths(
            status: status, fanout: fanout,
            qrzEnabled: false, clublogEnabled: false)
        XCTAssertEqual(MenuBarSignal.resolve(healths: healths), .attention)
    }

    func testAssemblyQrzAuthHoldNeedsActionOnlyWhenEnabled() {
        let status = StatusModel()
        status.state = .watching
        status.rumlogRunning = true
        let fanout = FanoutStatusModel()
        fanout.setAuthHalted("qrz", true)
        let enabled = MenuBarSignal.currentHealths(
            status: status, fanout: fanout, qrzEnabled: true, clublogEnabled: false)
        XCTAssertEqual(MenuBarSignal.resolve(healths: enabled), .attention)
        let disabled = MenuBarSignal.currentHealths(
            status: status, fanout: fanout, qrzEnabled: false, clublogEnabled: false)
        XCTAssertEqual(MenuBarSignal.resolve(healths: disabled), .up)
    }

    func testAssemblyClublogAuthHoldNeedsActionOnlyWhenEnabled() {
        let status = StatusModel()
        status.state = .watching
        status.rumlogRunning = true
        let fanout = FanoutStatusModel()
        fanout.setAuthHalted("clublog", true)
        let enabled = MenuBarSignal.currentHealths(
            status: status, fanout: fanout, qrzEnabled: false, clublogEnabled: true)
        XCTAssertEqual(MenuBarSignal.resolve(healths: enabled), .attention)
        let disabled = MenuBarSignal.currentHealths(
            status: status, fanout: fanout, qrzEnabled: false, clublogEnabled: false)
        XCTAssertEqual(MenuBarSignal.resolve(healths: disabled), .up)
    }

    func testAssemblyContainsTargetAndEveryChannel() {
        let status = StatusModel()
        status.state = .watching
        status.rumlogRunning = true
        let fanout = FanoutStatusModel()
        fanout.state = .listening
        let healths = MenuBarSignal.currentHealths(
            status: status, fanout: fanout, qrzEnabled: true, clublogEnabled: true)
        XCTAssertEqual(healths.map(\.id),
                       [.rumlogTarget, .fldigiRX, .n1mmUDP, .adifUdpRX, .qrzTX, .clublogTX])
    }
}
