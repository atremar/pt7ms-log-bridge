import SwiftUI
import AppKit

/// Main management window (design-doc v1.1, UI-Architektur).
/// Sidebar: the app-level pages first (Routing as the default view,
/// Settings, Log, History), then the RX channels (fldigi, N1MM UDP,
/// UDP In, File In) and the TX channels (RUMlogNG, qrz.com, clublog),
/// plus About/Quit. The N1MM UDP page shows Status and Settings
/// directly (the hub history lives on the History page); the other
/// channels show tabs (Status / History / Settings); the fixed TX
/// target RUMlogNG shows state, target identity and its settings
/// (autostart opt-in + the Automation permission status).
/// Sidebar destinations (file scope: the Routing page's clickable nodes
/// navigate via the same selection).
enum SidebarItem: String, Hashable {
    case general
    case log
    case history
    case routing
    case fldigi
    case udpN1MM
    case adifUdp
    case fileRX
    case rumlogNG
    case qrz
    case clublog
    case about
}

// MARK: - Sidebar badge

/// Gradient icon badge: white SF Symbol on a rounded gradient square — the
/// macOS System Settings look (design doc "Design-Sprache", 28.12.2026).
private struct SidebarBadge: View {
    let icon: String
    let gradient: (UInt32, UInt32)
    /// White badges (About) flip to a dark symbol.
    var symbolHex: UInt32 = 0xFFFFFF

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(LinearGradient(
                colors: [Self.color(gradient.0), Self.color(gradient.1)],
                startPoint: .top, endPoint: .bottom))
            .frame(width: 24, height: 24)
            .overlay(
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Self.color(symbolHex))
            )
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }
}

extension SidebarItem {
    /// Icon and gradient live here so the sidebar call sites carry no
    /// parallel icon list.
    var badgeIcon: String {
        switch self {
        case .routing: return "flowchart"
        case .general: return "gearshape"
        case .log: return "doc.text.magnifyingglass"
        case .history: return "clock.arrow.circlepath"
        case .fldigi: return "dot.radiowaves.left.and.right"
        case .udpN1MM: return "antenna.radiowaves.left.and.right"
        case .adifUdp: return "arrow.down.doc"
        case .fileRX: return "doc.badge.plus"
        case .rumlogNG: return "books.vertical"
        case .qrz: return "icloud.and.arrow.up"
        case .clublog: return "icloud.circle"
        case .about: return "info.circle"
        }
    }

    /// Gradient start/end per entry (sRGB hex), mirroring the System
    /// Settings badge palette.
    var badgeGradient: (UInt32, UInt32) {
        switch self {
        case .routing: return (0x40BCFF, 0x0060FF)   // blue
        case .general: return (0x898A8F, 0x67686E)   // gray
        case .log: return (0x94A3B8, 0x475569)       // slate
        case .history: return (0xFFA846, 0xFF6F00)   // orange
        case .fldigi: return (0x4ED98F, 0x12A85B)    // green
        case .udpN1MM: return (0x4ADEDE, 0x00A0A8)   // teal
        case .adifUdp: return (0xB272FF, 0x6228FF)   // violet
        case .fileRX: return (0x7C86FF, 0x3D4DB7)    // indigo
        case .rumlogNG: return (0xC2845C, 0x8A5426)  // brown
        case .qrz: return (0x5AC8FA, 0x0A84C4)       // sky blue
        case .clublog: return (0xFFC24B, 0xE08700)   // amber
        case .about: return (0xFFFFFF, 0xECECF0)     // white
        }
    }

    /// About's white badge needs a dark symbol; every other badge is white.
    var badgeSymbolHex: UInt32 {
        self == .about ? 0x1C1C1E : 0xFFFFFF
    }
}

struct MainWindowView: View {
    @State private var selection: SidebarItem? = .routing
    @EnvironmentObject private var legacy: LegacyAgentStatus

    var body: some View {
        NavigationSplitView {
            List {
                Section {
                    SidebarRow(item: .routing, title: "Routing", selection: $selection)
                    SidebarRow(item: .general, title: "Settings", selection: $selection)
                    SidebarRow(item: .log, title: "Log", selection: $selection)
                    SidebarRow(item: .history, title: "History", selection: $selection)
                }
                Section("RX") {
                    SidebarRow(item: .fldigi, title: "fldigi", selection: $selection)
                    SidebarRow(item: .udpN1MM, title: "N1MM UDP", selection: $selection)
                    SidebarRow(item: .adifUdp, title: "UDP In", selection: $selection)
                    SidebarRow(item: .fileRX, title: "File In", selection: $selection)
                }
                Section("TX") {
                    SidebarRow(item: .rumlogNG, title: "RUMlogNG", selection: $selection)
                    SidebarRow(item: .qrz, title: "qrz.com", selection: $selection)
                    SidebarRow(item: .clublog, title: "Clublog", selection: $selection)
                }
                Section {
                    SidebarRow(item: .about, title: "About", selection: $selection)
                    Button {
                        NSApp.terminate(nil)
                    } label: {
                        HStack(spacing: 10) {
                            SidebarBadge(icon: "power", gradient: (0xFF5E62, 0xFF0016))
                            Text("Quit")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 180)
        } detail: {
            VStack(spacing: 0) {
                if !legacy.agents.isEmpty {
                    LegacyAgentBanner()
                }
                switch selection {
                case .general, nil: GeneralSettingsView()
                case .log: BridgeLogView()
                case .history: HistoryView()
                case .routing: RoutingView(selection: $selection)
                case .fldigi: ChannelDetailView()
                case .udpN1MM: UdpChannelDetailView()
                case .adifUdp: AdifUdpChannelDetailView()
                case .fileRX: FileInChannelDetailView()
                case .rumlogNG: RumlogTargetView()
                case .qrz: QrzChannelDetailView()
                case .clublog: ClublogChannelDetailView()
                case .about: AboutView()
                }
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .background(GlobalHotkeyWindowCapture())
    }
}

/// Captures the `openWindow` action for the global hotkey: the Window
/// scene is presented at launch, so the capture exists from the start —
/// a closed window needs `openWindow` to come back.
private struct GlobalHotkeyWindowCapture: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.onAppear {
            GlobalHotkeyController.shared.openMainWindow = {
                openWindow(id: "main")
            }
        }
    }
}

/// Launch-time warning while the retired AutoImport agents are still
/// installed — parallel runs duplicate imports into RUMlogNG (one-click
/// removal: bootout + Trash, see LegacyAgentStatus).
private struct LegacyAgentBanner: View {
    @EnvironmentObject private var legacy: LegacyAgentStatus

    var body: some View {
        HStack(spacing: 12) {
            Label("Legacy AutoImport agents are still installed — running them in parallel duplicates imports into RUMlogNG.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
            Spacer()
            Button("Remove Legacy Agents") {
                legacy.removeAll()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.red.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - Sidebar row

/// Explicit button row instead of `List(selection:)` + `.tag()`: the selection
/// API proved unreliable here (only plain Buttons responded to clicks), so the
/// row sets the selection itself and draws its own highlight — rounded, with
/// hover feedback and the gradient icon badge (design doc 28.12.2026).
private struct SidebarRow: View {
    let item: SidebarItem
    let title: String
    @Binding var selection: SidebarItem?
    @State private var isHovering = false

    private var isSelected: Bool { selection == item }

    /// Selection wins over hover; both are subtle tints on the same
    /// rounded shape.
    private var rowBackground: Color {
        if isSelected { return Color.accentColor.opacity(0.18) }
        if isHovering { return Color.primary.opacity(0.06) }
        return .clear
    }

    var body: some View {
        Button {
            selection = item
        } label: {
            HStack(spacing: 10) {
                SidebarBadge(icon: item.badgeIcon,
                             gradient: item.badgeGradient,
                             symbolHex: item.badgeSymbolHex)
                Text(title)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .listRowBackground(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(rowBackground)
                .padding(.horizontal, 8)
        )
    }
}

// MARK: - General settings

private struct GeneralSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var legacy: LegacyAgentStatus
    @EnvironmentObject private var hotkey: GlobalHotkeyController
    @State private var logPathText = ""
    @State private var loginItemState: LoginItemService.State = .off

    private var hotkeyBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.hotkeyEnabled },
            set: { settings.update(settings.settings.with(hotkeyEnabled: $0)) }
        )
    }

    private var updateCheckBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.updateCheckEnabled },
            set: { settings.update(settings.settings.with(updateCheckEnabled: $0)) }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SettingsCard(title: "Startup") {
                    SettingsRow(title: "Launch PT7MS Bridge at login") {
                        Toggle("", isOn: Binding(
                            get: { loginItemState == .enabled },
                            set: { enabled in
                                LoginItemService.setEnabled(enabled)
                                loginItemState = LoginItemService.state
                            }))
                            .labelsHidden()
                    }
                    switch loginItemState {
                    case .needsApproval:
                        VStack(alignment: .leading, spacing: 6) {
                            Text("macOS is waiting for approval — enable PT7MS Bridge under Login Items.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Open System Settings") {
                                LoginItemService.openLoginItemsSettings()
                            }
                            .controlSize(.small)
                        }
                    case .enabled, .off:
                        if !LoginItemService.isAtInstallLocation {
                            Text("Registers the app at its current location — install it in /Applications first.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !legacy.agents.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Old auto-import agents: "
                                 + legacy.agents.map(\.lastPathComponent).joined(separator: ", ")
                                 + " — they would import every QSO into RUMlogNG a second time.")
                                .font(.caption)
                                .foregroundStyle(.red)
                            Button("Remove old agents") {
                                legacy.removeAll()
                            }
                            .controlSize(.small)
                        }
                    }
                }
                SettingsCard(title: "Global Hotkey") {
                    SettingsRow(title: "Enable the global hotkey (⌃⌥B)",
                                subtitle: "Opens the Bridge window from any app. The combination is fixed — switch it off if another tool needs ⌃⌥B.") {
                        Toggle("", isOn: hotkeyBinding).labelsHidden()
                    }
                    if let error = hotkey.registrationError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                SettingsCard(title: "Updates") {
                    SettingsRow(title: "Automatically check for updates",
                                subtitle: "Checks GitHub for a new version about once a day and offers it. Default off — no check runs until you allow it.") {
                        Toggle("", isOn: updateCheckBinding).labelsHidden()
                    }
                    SettingsRow(title: "Check for updates now") {
                        Button("Check now") {
                            UpdaterService.shared.checkNow()
                        }
                        .controlSize(.small)
                    }
                }
                SettingsCard(title: "Diagnostics") {
                    VStack(alignment: .leading, spacing: 4) {
                        PathField(label: "Log",
                                  placeholder: AppSettings.default.bridgeLogPath,
                                  text: $logPathText,
                                  defaultValue: AppSettings.default.bridgeLogPath,
                                  onSubmit: applyLogPath)
                        Text("Path applies on Return. Rotated logs (bridge.log1…5) remain in the same folder.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    SettingsRow(title: "UTC timestamps in bridge.log",
                                subtitle: "UTC stamps (…T22:42:59Z) or local time with offset. Default UTC.") {
                        Toggle("", isOn: Binding(
                            get: { settings.settings.logTimestampUTC },
                            set: { settings.update(settings.settings.with(logTimestampUTC: $0)) }))
                            .labelsHidden()
                    }
                }
            }
            .padding(20)
        }
        .onAppear {
            logPathText = settings.settings.bridgeLogPath
            loginItemState = LoginItemService.state
        }
        .navigationTitle("Settings")
    }

    private func applyLogPath() {
        let trimmed = logPathText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != settings.settings.bridgeLogPath else { return }
        settings.update(settings.settings.with(bridgeLogPath: trimmed))
    }
}

/// The log page: the one live log view, full window height, with the
/// configured log path as a small caption (the path is edited in
/// General → Settings → Diagnostics).
private struct BridgeLogView: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(settings.settings.bridgeLogPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .help("Configured in Settings → Diagnostics")
            BridgeLogTailView()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Log")
    }
}

/// Labeled path editor: label above a full-width, left-aligned field plus a
/// reset-to-default button. Applied on Return via `onSubmit`.
private struct PathField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    let defaultValue: String
    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            HStack(spacing: 8) {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onSubmit)
                Button("Reset to default") {
                    text = defaultValue
                    onSubmit()
                }
            }
        }
        // Forms lay out rows label-left / content-right; force the editor to
        // span the full row so the field sits at the left edge.
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Channel detail (fldigi)

private struct ChannelDetailView: View {
    enum ChannelTab: String, Hashable {
        case history, settings
    }

    @State private var tab: ChannelTab = .history

    var body: some View {
        // Status always visible above the tabs; segmented Picker + explicit
        // switch instead of TabView: the tabs are plain branches, so every
        // pane renders deterministically.
        VStack(spacing: 0) {
            StatusTab()
            Divider()
            Picker("Channel pane", selection: $tab) {
                Label("History", systemImage: "clock.arrow.circlepath").tag(ChannelTab.history)
                Label("Settings", systemImage: "gearshape").tag(ChannelTab.settings)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            Divider()
            switch tab {
            case .history: HistoryList()
            case .settings: ChannelSettingsView()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle("Channel: fldigi")
    }
}

/// Channel settings: source path, archive directory, import switches.
/// Target and policy are informational and live in the Status tab.
private struct ChannelSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var fldigiPathText = ""
    @State private var archivePathText = ""

    private var archiveIngestBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.archiveIngest },
            set: { settings.update(settings.settings.with(archiveIngest: $0)) }
        )
    }

    private var verifyImportsBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.verifyImports },
            set: { settings.update(settings.settings.with(verifyImports: $0)) }
        )
    }

    private var clearSourceBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.clearSourceAfterImport },
            set: { settings.update(settings.settings.with(clearSourceAfterImport: $0)) }
        )
    }

    private var fldigiEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.fldigiEnabled },
            set: { settings.update(settings.settings.with(fldigiEnabled: $0)) }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SettingsCard(title: "Source") {
                    SettingsRow(title: "Import QSOs from fldigi",
                                subtitle: "Off is off: the bridge stops watching the fldigi log — no new imports, no retries. Pending records keep waiting in the history; re-enabling resumes watching and retries them within 15 s.") {
                        Toggle("", isOn: fldigiEnabledBinding).labelsHidden()
                    }
                    PathField(label: "fldigi ADIF log",
                              placeholder: AppSettings.default.fldigiLogPath,
                              text: $fldigiPathText,
                              defaultValue: AppSettings.default.fldigiLogPath,
                              onSubmit: { apply(\.fldigiLogPath, fldigiPathText) })
                }
                SettingsCard(title: "Archive") {
                    SettingsRow(title: "Archive raw ADIF (RX debug only)",
                                subtitle: "RX debug only, off by default. Stores the raw ADIF exactly as fldigi wrote it, one subfolder per day; not needed for importing. QSO history lives in the History tab and is unaffected.") {
                        Toggle("", isOn: archiveIngestBinding).labelsHidden()
                    }
                    PathField(label: "Directory",
                              placeholder: AppSettings.default.archivePath,
                              text: $archivePathText,
                              defaultValue: AppSettings.default.archivePath,
                              onSubmit: { apply(\.archivePath, archivePathText) })
                }
                SettingsCard(title: "Import") {
                    SettingsRow(title: "Clear source log after import",
                                subtitle: "The watched file is fldigi's transitory temp log, not its logbook. After a fully successful import the bridge empties it; fldigi recreates it with the next logged QSO, so no data is lost. Disable this only if another program also monitors the same file.") {
                        Toggle("", isOn: clearSourceBinding).labelsHidden()
                    }
                    SettingsRow(title: "Verify imports against RUMlogNG",
                                subtitle: "After each import, the bridge re-reads RUMlogNG's log and checks that every QSO arrived. The result goes to the bridge log — nothing is retried. Off by default: one extra AppleScript call per batch.") {
                        Toggle("", isOn: verifyImportsBinding).labelsHidden()
                    }
                }
            }
            .padding(20)
        }
        .onAppear {
            fldigiPathText = settings.settings.fldigiLogPath
            archivePathText = settings.settings.archivePath
        }
    }

    /// Applies one path setting after trimming; empty values are ignored.
    private func apply(_ keyPath: WritableKeyPath<AppSettings, String>, _ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = settings.settings
        guard updated[keyPath: keyPath] != trimmed else { return }
        updated[keyPath: keyPath] = trimmed
        settings.update(updated)
    }
}

/// Status tab: live channel state only. The static Target/Policy cards
/// lived here since 24.12.2026 and moved back out on 30.12.2026 — they
/// duplicated the "Target: RUMlogNG" page and wasted the always-visible
/// status area on once-read constants.
private struct StatusTab: View {
    @EnvironmentObject private var status: StatusModel
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(status.statusDotColor)
                    .frame(width: 10, height: 10)
                Text(status.state.displayText)
                    .font(.headline)
                Text(settings.settings.fldigiLogPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let err = status.lastError {
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            // Only actionable while something is unsent: pending records from
            // a blocked import, or failed records that only the manual requeue
            // picks up again (the retry timer ignores them). The button sits
            // inline, trailing the counts line.
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text("\(status.pendingCount, format: .number.grouping(.never)) pending · \(status.importedCount, format: .number.grouping(.never)) imported")
                        .font(.callout)
                    if status.failedCount > 0 {
                        Text("· \(status.failedCount, format: .number.grouping(.never)) failed")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
                Spacer()
                if status.pendingCount > 0 || status.failedCount > 0 {
                    Button(status.failedCount > 0
                           ? "\(status.failedCount, format: .number.grouping(.never)) failed — Send pending now"
                           : "Send pending now") {
                        NotificationCenter.default.post(name: .init("manualImport"), object: nil)
                    }
                }
            }
            if let at = status.lastImportAt {
                Text("Last import: \(at.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - About

private struct AboutView: View {
    private static let githubURL = URL(string: "https://github.com/atremar/pt7ms-log-bridge")!
    private static let sponsorsURL = URL(string: "https://github.com/sponsors/atremar")!

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("PT7MS Bridge")
                .font(.title2.bold())
            Text("Routing QSOs for RUMlogNG, fldigi, qrz.com and Clublog")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Version:", value: version)
                LabeledContent("Author:", value: "Meno (PT7MS)")
                LabeledContent("Special thanks to:", value: "Hanspeter (HB9BFM)")
                LabeledContent("Source:") {
                    Link("github.com/atremar/pt7ms-log-bridge", destination: Self.githubURL)
                }
                LabeledContent("Sponsor me:") {
                    Link("github.com/sponsors/atremar", destination: Self.sponsorsURL)
                }
            }
            .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("About")
    }
}

// MARK: - History

private struct HistoryList: View {
    @EnvironmentObject private var status: StatusModel

    /// Table needs Identifiable rows; the record's dedupe key is stable
    /// across appends (a list offset would shift on every new entry).
    private struct Row: Identifiable {
        let id: String
        let entry: ImportEntry
    }

    @State private var confirmClear = false
    @State private var confirmReset = false

    var body: some View {
        if status.entries.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title)
                    .foregroundStyle(.secondary)
                Text("No history yet")
                    .font(.headline)
                Text("Saving disabled or nothing imported.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text("Import history")
                        .font(.headline)
                    Spacer()
                    Button("Clear history…") { confirmClear = true }
                        .disabled(status.importedCount == 0)
                        .controlSize(.small)
                    Button("Reset all…") { confirmReset = true }
                        .disabled(status.pendingCount == 0
                                  && status.importedCount == 0
                                  && status.failedCount == 0)
                        .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                let rows = status.entries.reversed().map {
                    Row(id: $0.record.dedupeKey, entry: $0)
                }
                Table(rows) {
                TableColumn("") { row in
                    Circle()
                        .fill(statusColor(row.entry.status))
                        .frame(width: 8, height: 8)
                        .help(statusHelpText(row.entry.status))
                }
                .width(24)
                TableColumn("Call") { row in
                    Text(row.entry.record.call)
                        .font(.callout.monospaced().weight(.medium))
                }
                .width(min: 70, ideal: 100)
                TableColumn("Date / Time") { row in
                    Text(timestamp(row.entry))
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
                .width(min: 130, ideal: 150)
                TableColumn("Band · Mode") { row in
                    Text("\(row.entry.record.band) · \(row.entry.record.mode)")
                        .font(.callout)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
            }
            }
            .confirmationDialog(
                "Clear history?",
                isPresented: $confirmClear,
                titleVisibility: .visible
            ) {
                Button("Clear \(status.importedCount, format: .number.grouping(.never)) imported QSO\(status.importedCount == 1 ? "" : "s")", role: .destructive) {
                    NotificationCenter.default.post(name: .clearHistory, object: nil)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Pending and failed records stay. The bridge remembers these QSOs, so they are not imported again.")
            }
            .confirmationDialog(
                "Reset all?",
                isPresented: $confirmReset,
                titleVisibility: .visible
            ) {
                Button("Reset \(status.pendingCount + status.importedCount + status.failedCount, format: .number.grouping(.never)) entries and forget all QSOs",
                       role: .destructive) {
                    NotificationCenter.default.post(name: .resetIngest, object: nil)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The bridge forgets every QSO it has seen: QSOs still present in fldigi's log.adif are imported into RUMlogNG again — as duplicates.")
            }
        }
    }
}

private func statusColor(_ status: ImportEntry.Status) -> Color {
    switch status {
    case .imported: return .green
    case .pending: return .orange
    case .error: return .red
    }
}

/// Tooltip for the status dot (the table shows only the color).
private func statusHelpText(_ status: ImportEntry.Status) -> String {
    switch status {
    case .imported: return "imported"
    case .pending: return "pending"
    case .error: return "error"
    }
}

/// QSO timestamp formatted "YYYY-MM-DD HH:MM" from the raw ADIF fields.
private func timestamp(_ entry: ImportEntry) -> String {
    qsoTimestamp(entry.record)
}

private func qsoTimestamp(_ record: AdifRecord) -> String {
    let date = record.qsoDate
    let time = record.timeOn
    guard date.count == 8, time.count >= 4 else { return "\(date) \(time)" }
    return "\(date.prefix(4))-\(date.dropFirst(4).prefix(2))-\(date.suffix(2))"
        + " \(time.prefix(2)):\(time.dropFirst(2).prefix(2))"
}

// MARK: - Channel detail (N1MM UDP, fan-out RX)

/// Same tab mechanics as the fldigi channel: segmented picker + explicit
/// switch instead of TabView.
private struct UdpChannelDetailView: View {
    enum ChannelTab: String, Hashable {
        case history, settings
    }

    var body: some View {
        VStack(spacing: 0) {
            UdpStatusTab()
            Divider()
            UdpSettingsView()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle("Channel: N1MM UDP")
    }
}

/// Status: always visible above the tabs (listener health plus the upload
/// queue counters).
private struct UdpStatusTab: View {
    @EnvironmentObject private var fanout: FanoutStatusModel
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(fanout.statusDotColor)
                    .frame(width: 10, height: 10)
                Text(udpStateText)
                    .font(.headline)
                Text("port \(settings.settings.udpPort, format: .number.grouping(.never))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let err = fanout.lastError {
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 6) {
                Text("\(fanout.receivedCount, format: .number.grouping(.never)) received \u{00b7} \(fanout.pendingCount, format: .number.grouping(.never)) pending \u{00b7} \(fanout.uploadedCount, format: .number.grouping(.never)) uploaded")
                    .font(.callout)
                if fanout.failedCount > 0 {
                    Text("\u{00b7} \(fanout.failedCount, format: .number.grouping(.never)) failed")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
                if fanout.deletedCount > 0 {
                    Text("\u{00b7} \(fanout.deletedCount, format: .number.grouping(.never)) deleted")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let at = fanout.lastReceivedAt {
                Text("Last broadcast received: \(at.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if fanout.receivedCount == 0 {
                // Ambiguous by design (no QSO logged vs. RUMlogNG not
                // sending) — a hint, not a red error.
                Text("No broadcast received yet — log a QSO in your log program and check its UDP broadcast setup (N1MM-style Contact Info, host 127.0.0.1, port \(settings.settings.udpPort, format: .number.grouping(.never))).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The state text in the UDP-In page's vocabulary — the same
    /// receiving/off/error wording on both UDP pages.
    private var udpStateText: String {
        switch fanout.state {
        case .disabled: return "Off"
        case .listening: return "Receiving"
        case .failed: return "Error"
        }
    }
}

/// History of received broadcasts. The Upload column shows the qrz.com
/// state; "Reset all…" removes ALL entries (pending, uploaded, failed)
/// and the dedupe memory — a re-broadcast re-adds the QSO.
/// The hub history (the sidebar page): every QSO that went through the
/// fan-out hub — the N1MM broadcasts, the UDP-In Routing, the File-In
/// imports — with the upload state per target. One table, all paths.
private struct HistoryView: View {
    var body: some View {
        VStack(spacing: 0) {
            UdpHistoryList()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle("History")
    }
}

private struct UdpHistoryList: View {
    @EnvironmentObject private var fanout: FanoutStatusModel
    @State private var confirmClear = false

    /// Table needs Identifiable rows; the record's dedupe key is stable
    /// across appends (a list offset would shift on every new entry).
    private struct Row: Identifiable {
        let id: String
        let entry: FanoutEntry
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Received broadcasts")
                    .font(.headline)
                Spacer()
                Button("Retry failed") {
                    NotificationCenter.default.post(name: .fanoutRetryFailed, object: nil)
                }
                    .disabled(fanout.failedCount == 0 && fanout.clublogFailedCount == 0)
                    .controlSize(.small)
                Button("Reset all…") { confirmClear = true }
                    .disabled(fanout.receivedCount == 0)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            let rows = fanout.entries.reversed().map {
                Row(id: $0.record.dedupeKey, entry: $0)
            }
            Table(rows) {
                TableColumn("Call") { row in
                    Text(row.entry.record.call)
                        .font(.callout.monospaced().weight(.medium))
                        .contextMenu {
                            Button("Forget this QSO") {
                                NotificationCenter.default.post(
                                    name: .fanoutForgetEntry,
                                    object: row.entry.record.dedupeKey)
                            }
                        }
                }
                .width(min: 70, ideal: 100)
                TableColumn("Date / UTC") { row in
                    Text(qsoTimestamp(row.entry.record))
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
                .width(min: 130, ideal: 150)
                TableColumn("Band \u{00b7} Mode") { row in
                    Text("\(row.entry.record.band) \u{00b7} \(row.entry.record.mode)")
                        .font(.callout)
                }
                .width(min: 90, ideal: 110)
                TableColumn("Format") { row in
                    Text(row.entry.sourceFormat ?? "\u{2013}")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 90)
                TableColumn("RX Channel") { row in
                    Text(row.entry.sourceChannel ?? "\u{2013}")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 90)
                // Upload state per target (store model: state per QSO+TX).
                // Option B (26.12.2026): a disabled target tracks nothing —
                // its column shows "—" until it is enabled (the backfill
                // then queues the earlier QSOs).
                TableColumn("qrz.com") { row in
                    uploadBadge(row.entry, tx: "qrz")
                }
                .width(min: 60, ideal: 70)
                TableColumn("Clublog") { row in
                    uploadBadge(row.entry, tx: "clublog")
                }
                .width(min: 60, ideal: 70)
            }
            .confirmationDialog(
                "Reset all?",
                isPresented: $confirmClear,
                titleVisibility: .visible
            ) {
                Button("Reset \(fanout.receivedCount, format: .number.grouping(.never)) entries and forget all QSOs", role: .destructive) {
                    NotificationCenter.default.post(name: .clearFanoutHistory, object: nil)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This only clears the Bridge's list — nothing is removed in your log program or the cloud logbooks. If the same QSO is broadcast again, it is listed here and uploaded again.")
            }
        }
    }

    @ViewBuilder
    private func uploadBadge(_ entry: FanoutEntry, tx: String) -> some View {
        switch entry.uploadState(for: tx)?.status {
        case .uploaded:
            Text("uploaded").font(.caption).foregroundStyle(.green)
        case .failed:
            Text("failed").font(.caption).foregroundStyle(.red)
        case .deleted:
            Text("deleted").font(.caption).foregroundStyle(.secondary)
        case .skipped:
            Text("skipped").font(.caption).foregroundStyle(.secondary)
        case .pending:
            Text("pending").font(.caption).foregroundStyle(.orange)
        case .none:
            // Option B (26.12.2026): the target was disabled when this QSO
            // arrived — not tracked, nothing queued (enabling backfills).
            Text("—").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Settings tab: listener toggle and UDP port.
private struct UdpSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var portText = ""
    @State private var udpArchivePathText = ""

    private var udpEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.udpEnabled },
            set: { settings.update(settings.settings.with(udpEnabled: $0)) }
        )
    }

    private var udpArchiveBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.udpArchiveEnabled },
            set: { settings.update(settings.settings.with(udpArchiveEnabled: $0)) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCard(title: "Listener") {
                SettingsRow(title: "N1MM contact info broadcasts",
                            subtitle: "Receives N1MM-compatible contact broadcasts from your log program (RUMlogNG, MacLoggerDX, …). A broadcast means the QSO is already logged — it triggers the cloud uploads, never an import.") {
                    Toggle("", isOn: udpEnabledBinding).labelsHidden()
                }
            }
            SettingsCard(title: "Port") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        TextField(AppSettings.default.udpPort.description, text: $portText)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 120)
                            .onSubmit(applyPort)
                        Button("Reset to default") {
                            portText = AppSettings.default.udpPort.description
                            applyPort()
                        }
                    }
                    Text("Applied on Return. Default \(AppSettings.default.udpPort, format: .number.grouping(.never)) (N1MM convention) — RUMlogNG and MacLoggerDX share it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if settings.settings.udpPort == settings.settings.adifUdpPort {
                        Text("Port conflict: UDP In (the second listener) uses the same port — only one listener can own a port. Change one of the two.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            SettingsCard(title: "Archive") {
                SettingsRow(title: "Archive raw broadcasts (RX debug only)",
                            subtitle: "RX debug only, off by default. Stores every contact datagram exactly as it arrived, one subfolder per day; not needed for uploading.") {
                    Toggle("", isOn: udpArchiveBinding).labelsHidden()
                }
                PathField(label: "Directory",
                          placeholder: AppSettings.default.udpArchivePath,
                          text: $udpArchivePathText,
                          defaultValue: AppSettings.default.udpArchivePath,
                          onSubmit: { applyArchivePath() })
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
        .onAppear {
            portText = settings.settings.udpPort.description
            udpArchivePathText = settings.settings.udpArchivePath
        }
    }

    private func applyArchivePath() {
        let trimmed = udpArchivePathText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != settings.settings.udpArchivePath else { return }
        settings.update(settings.settings.with(udpArchivePath: trimmed))
    }

    private func applyPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespaces)
        guard let value = Int(trimmed), (1...65535).contains(value) else { return }
        guard value != settings.settings.udpPort else { return }
        settings.update(settings.settings.with(udpPort: value))
    }
}

// MARK: - RX channel (ADIF UDP, observation)

/// ADIF UDP channel page: status on top, the mode's history in the
/// middle, settings below — one page, no tabs. The Mode picker (in the
/// settings) drives the middle live: Observe shows the datagram list,
/// Ingest the import history, Routing points at the sidebar's hub
/// history (the per-datagram evidence lives in the bridge log and the
/// opt-in raw archive).
private struct AdifUdpChannelDetailView: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(spacing: 0) {
            AdifUdpStatusSection()
            Divider()
            switch settings.settings.adifUdpRole {
            case .observation:
                ObserveHistoryList()
                    .padding(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .ingest:
                AdifUdpIngestHistoryList()
            case .routing:
                VStack(alignment: .leading, spacing: 4) {
                    Text("Routing mode — the hub history lives in the sidebar (History): every routed QSO with its upload state.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
            }
            Divider()
            AdifUdpSettingsView()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle("Channel: UDP In")
    }
}

private struct AdifUdpStatusSection: View {
    @EnvironmentObject private var fanout: FanoutStatusModel
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(statusText)
                    .font(.headline)
                Text("port \(settings.settings.adifUdpPort, format: .number.grouping(.never))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if case .failed(let message) = fanout.adifUdpState {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 6) {
                Text("\(fanout.adifUdpReceivedCount, format: .number.grouping(.never)) received")
                    .font(.callout)
                if settings.settings.adifUdpRole == .ingest {
                    Text("· \(fanout.adifUdpIngestPending, format: .number.grouping(.never)) pending · \(fanout.adifUdpIngestImported, format: .number.grouping(.never)) imported")
                        .font(.callout)
                    if fanout.adifUdpIngestFailed > 0 {
                        Text("· \(fanout.adifUdpIngestFailed, format: .number.grouping(.never)) failed")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
            if let at = fanout.adifUdpLastReceivedAt {
                Text("Last broadcast received: \(at.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            switch settings.settings.adifUdpRole {
            case .ingest:
                Text("Mode: RUMlogNG Ingest — QSOs are imported into RUMlogNG.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ingestBlock
            case .routing:
                Text("Mode: Routing — QSOs go straight to the cloud logbooks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .observation:
                Text("Mode: Observe — everything your logger sends goes to the bridge log; nothing is forwarded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The ingest pipeline block (role Ingest): counters, TCC badge, error
    /// and manual retrigger — fed by the UdpIngestEngine via the status model.
    @ViewBuilder
    private var ingestBlock: some View {
        if case .error(let message) = fanout.adifUdpIngestState {
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
        }
        if case .rumlogNotRunning = fanout.adifUdpIngestState {
            Text("RUMlogNG is not running — your QSOs are waiting and will be imported when it starts.")
                .font(.callout)
                .foregroundStyle(.orange)
        }
        if fanout.adifUdpIngestPending > 0 || fanout.adifUdpIngestFailed > 0 {
            Button("Send pending now") {
                NotificationCenter.default.post(name: .udpIngestManualRetry, object: nil)
            }
            .controlSize(.small)
        }
    }

    private var statusColor: Color {
        switch fanout.adifUdpState {
        case .disabled: return .gray
        case .listening: return .green
        case .failed: return .red
        }
    }

    private var statusText: String {
        switch fanout.adifUdpState {
        case .disabled: return "Off"
        case .listening: return "Receiving"
        case .failed: return "Error"
        }
    }
}

/// Ingest history (role Ingest): the channel's own store entries as a table
/// — Call, Date/Time, the sniffed wire format and the import status. Own
/// history, no mixing with the fldigi history or the fan-out history.
/// The Observe mode's History (26.12.2026): one row per received
/// datagram — the observation surface without routing anything.
private struct ObserveHistoryList: View {
    @EnvironmentObject private var fanout: FanoutStatusModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Received datagrams")
                    .font(.headline)
                Spacer()
                Button("Reset all…") { fanout.clearAdifUdpObserveEntries() }
                    .disabled(fanout.adifUdpObserveEntries.isEmpty)
                    .controlSize(.small)
            }
            if fanout.adifUdpObserveEntries.isEmpty {
                Text("Nothing received yet — every datagram also lands in the bridge log and the raw archive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Logged and archived, nothing forwarded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(fanout.adifUdpObserveEntries) { info in
                    HStack(spacing: 6) {
                        Text(info.receivedAt.formatted(date: .omitted, time: .standard))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(info.kindLabel)
                            .font(.caption)
                            .lineLimit(1)
                        Text(info.detail ?? "—")
                            .font(.callout)
                            .lineLimit(1)
                        Spacer()
                        Text("\(info.byteCount, format: .number.grouping(.never)) bytes")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AdifUdpIngestHistoryList: View {
    @EnvironmentObject private var fanout: FanoutStatusModel
    @State private var confirmReset = false

    private struct Row: Identifiable {
        let id: String
        let entry: ImportEntry
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Import history")
                    .font(.headline)
                Spacer()
                Button("Reset all…") { confirmReset = true }
                    .disabled(fanout.adifUdpIngestPending == 0
                              && fanout.adifUdpIngestImported == 0
                              && fanout.adifUdpIngestFailed == 0)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            let rows = fanout.adifUdpIngestEntries.reversed().map {
                Row(id: $0.record.dedupeKey, entry: $0)
            }
            Table(rows) {
                TableColumn("Call") { row in
                    Text(row.entry.record.call)
                        .font(.callout.monospaced().weight(.medium))
                }
                .width(min: 70, ideal: 100)
                TableColumn("Date / Time") { row in
                    Text(qsoTimestamp(row.entry.record))
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
                TableColumn("Format") { row in
                    Text(row.entry.sourceFormat ?? "–")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                TableColumn("Status") { row in
                    Text(statusLabel(row.entry.status))
                        .font(.callout)
                        .foregroundStyle(statusColor(row.entry.status))
                }
            }
        }
        .confirmationDialog(
            "Reset all?",
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button("Reset \(fanout.adifUdpIngestPending + fanout.adifUdpIngestImported + fanout.adifUdpIngestFailed, format: .number.grouping(.never)) entries and forget all QSOs",
                   role: .destructive) {
                NotificationCenter.default.post(name: .udpIngestReset, object: nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The bridge forgets every QSO it has seen on this channel: a re-send of the same QSO is imported into RUMlogNG again — as duplicates.")
        }
    }

    private func statusLabel(_ status: ImportEntry.Status) -> String {
        switch status {
        case .imported: return "imported"
        case .pending: return "pending"
        case .error: return "failed"
        }
    }
}

private struct AdifUdpSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var portText = ""
    @State private var archivePathText = ""

    private var adifUdpEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.adifUdpEnabled },
            set: { settings.update(settings.settings.with(adifUdpEnabled: $0)) }
        )
    }

    private var adifUdpArchiveBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.adifUdpArchiveEnabled },
            set: { settings.update(settings.settings.with(adifUdpArchiveEnabled: $0)) }
        )
    }

    private var adifUdpRoleBinding: Binding<UdpInRole> {
        Binding(
            get: { settings.settings.adifUdpRole },
            set: { settings.update(settings.settings.with(adifUdpRole: $0)) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCard(title: "Mode") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Mode", selection: adifUdpRoleBinding) {
                        Text("Observe").tag(UdpInRole.observation)
                        Text("RUMlogNG Ingest").tag(UdpInRole.ingest)
                        Text("Routing").tag(UdpInRole.routing)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text("Observe: everything your logger sends goes to the bridge log — nothing is forwarded. RUMlogNG Ingest: new QSOs are imported into RUMlogNG; duplicates are skipped. Routing: new QSOs go straight to the enabled cloud logbooks (qrz.com, Clublog) — RUMlogNG is not involved. Applies immediately, no restart.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            SettingsCard(title: "Listener") {
                SettingsRow(title: "Receive UDP broadcasts",
                            subtitle: "Receives whatever your logger broadcasts — N1MM-style XML or ADIF, both work — and writes every transmission to the bridge log.") {
                    Toggle("", isOn: adifUdpEnabledBinding).labelsHidden()
                }
            }
            SettingsCard(title: "Port") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        TextField(AppSettings.default.adifUdpPort.description, text: $portText)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 120)
                            .onSubmit(applyPort)
                        Button("Reset to default") {
                            portText = AppSettings.default.adifUdpPort.description
                            applyPort()
                        }
                    }
                    Text("Applied on Return. Default \(AppSettings.default.adifUdpPort, format: .number.grouping(.never)) (WSJT-X Secondary UDP Server convention) — set your logger's UDP output to this port.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if settings.settings.udpPort == settings.settings.adifUdpPort {
                        Text("Port conflict: the N1MM UDP listener uses the same port — only one listener can own a port. Change one of the two.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            SettingsCard(title: "Archive") {
                SettingsRow(title: "Archive incoming broadcasts (troubleshooting)",
                            subtitle: "Off by default. Saves everything exactly as it arrived, one folder per day — handy when something doesn't work.") {
                    Toggle("", isOn: adifUdpArchiveBinding).labelsHidden()
                }
                PathField(label: "Directory",
                          placeholder: AppSettings.default.adifUdpArchivePath,
                          text: $archivePathText,
                          defaultValue: AppSettings.default.adifUdpArchivePath,
                          onSubmit: { applyArchivePath() })
            }
        }
        .padding(20)
        .onAppear {
            portText = settings.settings.adifUdpPort.description
            archivePathText = settings.settings.adifUdpArchivePath
        }
    }

    private func applyArchivePath() {
        let trimmed = archivePathText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != settings.settings.adifUdpArchivePath else { return }
        settings.update(settings.settings.with(adifUdpArchivePath: trimmed))
    }

    private func applyPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespaces)
        guard let value = Int(trimmed), (1...65535).contains(value) else { return }
        guard value != settings.settings.adifUdpPort else { return }
        settings.update(settings.settings.with(adifUdpPort: value))
    }
}

// MARK: - RX channel (File In)

/// File In channel page: status always visible (the picked file, the
/// record count, the result per role), below tabs History (default) and
/// Settings (the mode picker and the file picker).
private struct FileInChannelDetailView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                FileInStatusSection()
                Divider()
                FileInSettingsView()
                Divider()
                FileInHistorySection()
            }
            .padding(20)
        }
        .navigationTitle("Channel: File In")
    }
}

private struct FileInStatusSection: View {
    @EnvironmentObject private var fanout: FanoutStatusModel
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(modeLabel)
                    .font(.headline)
                Spacer()
                Button("Import ADIF file…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.begin { response in
                        guard response == .OK, let url = panel.url else { return }
                        NotificationCenter.default.post(name: .fileInProcess, object: url)
                    }
                }
                .buttonStyle(.bordered)
            }
            if let fileName = fanout.fileInFileName {
                Text(fileName)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("No file picked yet — pick one above.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if case .error(let message) = fanout.fileInState {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if case .detected(let count) = fanout.fileInState {
                Text("\(count, format: .number.grouping(.never)) QSOs detected")
                    .font(.callout)
            } else {
                HStack(spacing: 6) {
                    Text("\(fanout.fileInRecordCount, format: .number.grouping(.never)) QSOs in file")
                        .font(.callout)
                    if settings.settings.fileInRole == .compare {
                        checkCountsText
                            .font(.callout)
                    } else {
                        Text("· \(fanout.fileInIngestPending, format: .number.grouping(.never)) pending · \(fanout.fileInIngestImported, format: .number.grouping(.never)) imported")
                            .font(.callout)
                    }
                }
                disabledTargetHints
            }
            // The start button stays visible while a file with records is
            // loaded. Compare starts the mandatory logbook check; the
            // import follows via the report's Import button.
            if fanout.fileInRecordCount > 0 {
                Button(startLabel) {
                    NotificationCenter.default.post(name: .fileInStart, object: nil)
                }
                .buttonStyle(.borderedProminent)
            }
            // The mode headline above names the role; the factual mode
            // explanation lives below the mode switch (Settings card).
            if settings.settings.fileInRole == .ingest {
                ingestBlock
            }
            if let error = fanout.fileInDryRunReport?.error, !fanout.fileInDryRunRunning {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The ingest pipeline block (role RUMlogNG Ingest): TCC badge, error,
    /// not-running hint and manual retrigger — mirrors the UDP In page.
    @ViewBuilder private var ingestBlock: some View {
        if case .error(let message) = fanout.fileInIngestState {
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
        }
        if case .rumlogNotRunning = fanout.fileInIngestState {
            Text("RUMlogNG is not running — your QSOs are waiting and will be imported when it starts.")
                .font(.callout)
                .foregroundStyle(.orange)
        }
        if fanout.fileInIngestPending > 0 || fanout.fileInIngestFailed > 0 {
            Button("Send pending now") {
                NotificationCenter.default.post(name: .fileIngestManualRetry, object: nil)
            }
            .controlSize(.small)
        }
    }

    /// Import-all hint: QSOs went pending while a cloud target is off —
    /// the File In page names it instead of leaving the counts ambiguous.
    @ViewBuilder private var disabledTargetHints: some View {
        if settings.settings.fileInRole == .compare {
            if !settings.settings.qrzEnabled && !settings.settings.clublogEnabled,
               fanout.pendingCount > 0 || fanout.clublogPendingCount > 0 {
                Text("qrz.com and Clublog are off — the missing QSOs wait until a logbook is switched on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                if !settings.settings.qrzEnabled && fanout.pendingCount > 0 {
                    Text("qrz.com is off — \(fanout.pendingCount, format: .number.grouping(.never)) QSO(s) wait until it is switched on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !settings.settings.clublogEnabled && fanout.clublogPendingCount > 0 {
                    Text("Clublog is off — \(fanout.clublogPendingCount, format: .number.grouping(.never)) QSO(s) wait until it is switched on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The start button's label: it names what the click will do.
    private var startLabel: String {
        switch settings.settings.fileInRole {
        case .compare:
            return "Check logbooks for missing QSOs"
        case .ingest:
            return "Import into RUMlogNG"
        }
    }

    /// The compare counts suffix: check progress while running, the
    /// report's counts afterwards — nothing without a report (the
    /// shared target counters live on the TX pages and the Routing
    /// view, not here).
    @ViewBuilder private var checkCountsText: some View {
        if fanout.fileInDryRunRunning {
            Text("· checking logbooks… \(fanout.fileInDryRunDone, format: .number.grouping(.never))/\(fanout.fileInDryRunTotal, format: .number.grouping(.never))")
        } else if let report = fanout.fileInDryRunReport {
            let present = report.entries.filter { $0.presence == .present }.count
            let missing = report.entries.filter { $0.presence == .missing }.count
            let unchecked = report.entries.count - present - missing
            Text("· \(present, format: .number.grouping(.never)) already in the logbook · \(missing, format: .number.grouping(.never)) missing · \(unchecked, format: .number.grouping(.never)) could not be checked")
        }
    }

    private var modeLabel: String {
        switch settings.settings.fileInRole {
        case .compare: return "Compare"
        case .ingest: return "RUMlogNG Ingest"
        }
    }
}

private struct FileInHistorySection: View {
    @EnvironmentObject private var fanout: FanoutStatusModel
    @EnvironmentObject private var settings: SettingsStore
    @State private var confirmReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Results")
                    .font(.headline)
                Spacer()
                Button(resetButtonLabel) { confirmReset = true }
                    .disabled(resetDisabled)
                    .controlSize(.small)
            }
            switch settings.settings.fileInRole {
            case .compare:
                if let report = fanout.fileInDryRunReport {
                    checkResultList(report)
                } else {
                    Text("No results yet — pick a file and check it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .ingest:
                if fanout.fileInIngestEntries.isEmpty {
                    Text("No QSOs imported yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(fanout.fileInIngestEntries, id: \.record.dedupeKey) { entry in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusColor(entry.status))
                                .frame(width: 8, height: 8)
                            Text(entry.record.call)
                                .font(.callout)
                            Text("\(entry.record.band) \(entry.record.mode)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(statusLabel(entry.status))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            resetDialogTitle,
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button(resetActionLabel, role: .destructive) {
                switch settings.settings.fileInRole {
                case .compare:
                    fanout.clearDryRunReport()
                case .ingest:
                    NotificationCenter.default.post(name: .fileIngestReset, object: nil)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            switch settings.settings.fileInRole {
            case .compare:
                Text("The check report is cleared. QSOs already sent stay in the logbooks; the shared fan-out history is not touched.")
            case .ingest:
                Text("The bridge forgets every QSO it has imported from files on this channel: importing the same file again adds the QSOs to RUMlogNG again — as duplicates.")
            }
        }
    }

    private var resetButtonLabel: String {
        switch settings.settings.fileInRole {
        case .compare: return "Clear report…"
        case .ingest: return "Reset all…"
        }
    }

    private var resetDisabled: Bool {
        switch settings.settings.fileInRole {
        case .compare:
            return fanout.fileInDryRunReport == nil
        case .ingest:
            return fanout.fileInIngestPending == 0
                && fanout.fileInIngestImported == 0
                && fanout.fileInIngestFailed == 0
        }
    }

    private var resetDialogTitle: String {
        switch settings.settings.fileInRole {
        case .compare: return "Clear report?"
        case .ingest: return "Reset all?"
        }
    }

    private var resetActionLabel: String {
        switch settings.settings.fileInRole {
        case .compare:
            return "Clear report"
        case .ingest:
            let count = fanout.fileInIngestPending + fanout.fileInIngestImported
                + fanout.fileInIngestFailed
            return "Reset \(count) entries and forget all QSOs"
        }
    }

    private func statusLabel(_ status: ImportEntry.Status) -> String {
        switch status {
        case .imported: return "imported"
        case .pending: return "pending"
        case .error: return "failed"
        }
    }

    /// The check result list: one row per QSO with a dot per logbook.
    /// The dots start as the check's verdicts (green = already in the
    /// logbook, red = missing, gray = not checked) and switch to the
    /// live send states once the confirmed import runs (orange = being
    /// sent, green = sent, red = failed).
    @ViewBuilder private func checkResultList(_ report: FileInDryRunEngine.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !report.notCheckedTargets.isEmpty {
                Text("Not checked: \(report.notCheckedTargets.joined(separator: ", ")) — no logbook query yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = report.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if report.entries.isEmpty {
                Text("Nothing to report.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 6) {
                    Text("qrz")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .leading)
                    Text("clublog")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)
                    Spacer()
                }
                ForEach(Array(dryRunRows(report).enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(dot(for: row.record, target: "qrz", presence: row.presence["qrz"]))
                            .frame(width: 8, height: 8)
                            .frame(width: 32, alignment: .leading)
                        Circle()
                            .fill(dot(for: row.record, target: "clublog", presence: row.presence["clublog"]))
                            .frame(width: 8, height: 8)
                            .frame(width: 44, alignment: .leading)
                        Text(row.record.call)
                            .font(.callout)
                        Text("\(row.record.band) \(row.record.mode)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(qsoTimestamp(row.record))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                // The import offer lives with the report (26.12.2026): a
                // persistent button instead of the 1x-only confirmation
                // dialog (which came up empty on focus loss). Re-running
                // the check or Clear report… re-arms it.
                if report.error == nil, !report.missingKeys.isEmpty,
                   !fanout.fileInDeltaImportDone {
                    Button("Import \(report.missingKeys.count, format: .number.grouping(.never)) missing QSO(s)") {
                        fanout.fileInDeltaImportDone = true
                        NotificationCenter.default.post(name: .fileInImportDelta, object: nil)
                    }
                }
            }
        }
    }

    /// Groups the report entries per QSO: one row with a presence value
    /// per target ID — a target without an entry was not checked.
    private func dryRunRows(_ report: FileInDryRunEngine.Report)
        -> [(record: AdifRecord, presence: [String: Presence])] {
        var order: [String] = []
        var byKey: [String: (record: AdifRecord, presence: [String: Presence])] = [:]
        for entry in report.entries {
            if byKey[entry.record.dedupeKey] == nil {
                order.append(entry.record.dedupeKey)
                byKey[entry.record.dedupeKey] = (entry.record, [:])
            }
            byKey[entry.record.dedupeKey]?.presence[entry.targetID] = entry.presence
        }
        return order.compactMap { byKey[$0] }
    }

    /// One dot per logbook, purely from the check's verdict — except for
    /// a missing QSO after the confirmed import started: its live send
    /// state overlays the red (orange = being sent, green = sent, red =
    /// failed). The overlay is gated on the import having run
    /// (26.12.2026): a stale store state from an earlier route (an earlier
    /// UDP upload, a cloud deletion done by hand) must not masquerade as
    /// "present" — before the import the check's verdict rules. Store
    /// states from other routes never color a logbook that was not part
    /// of the check (gray, not history).
    private func dot(for record: AdifRecord, target: String, presence: Presence?) -> Color {
        if presence == .missing, fanout.fileInDeltaImportDone,
           let state = fanoutEntriesByKey[record.dedupeKey]?.uploadState(for: target) {
            switch state.status {
            case .uploaded: return .green
            case .pending: return .orange
            case .failed: return .red
            case .deleted, .skipped: return .gray
            }
        }
        switch presence {
        case .present: return .green
        case .missing: return .red
        case .notVerifiable, nil: return .gray
        }
    }

    private var fanoutEntriesByKey: [String: FanoutEntry] {
        Dictionary(fanout.entries.map { ($0.record.dedupeKey, $0) },
                   uniquingKeysWith: { first, _ in first })
    }
}

private struct FileInSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore

    private var fileInRoleBinding: Binding<FileInRole> {
        Binding(
            get: { settings.settings.fileInRole },
            set: { settings.update(settings.settings.with(fileInRole: $0)) }
        )
    }

    private var watchfolderBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.fileInWatchfolderEnabled },
            set: { settings.update(settings.settings.with(fileInWatchfolderEnabled: $0)) }
        )
    }

    private var modeCaption: String {
        switch settings.settings.fileInRole {
        case .compare:
            return "Compare: the file's QSOs are checked against the selected logbooks; missing QSOs are imported only after you confirm. Use it with a RUMlogNG ADIF export. Applies immediately, no restart."
        case .ingest:
            return "RUMlogNG Ingest: imports the file's QSOs into RUMlogNG (duplicates skipped). RUMlogNG broadcasts them; the Bridge uploads to the enabled cloud logbooks — switch them off to keep QSOs pending. Applies immediately."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCard(title: "Mode") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Mode", selection: fileInRoleBinding) {
                        Text("Compare").tag(FileInRole.compare)
                        Text("RUMlogNG Ingest").tag(FileInRole.ingest)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(modeCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            SettingsCard(title: "Watchfolder") {
                SettingsRow(title: FileInWatchfolder.inboxPath,
                            subtitle: "ADIF files dropped here are processed automatically. Processed files move to processed/.") {
                    Toggle("", isOn: watchfolderBinding).labelsHidden()
                }
            }
            if settings.settings.fileInRole == .compare {
                SettingsCard(title: "Logbooks") {
                    FileInLogbookToggle(id: "qrz", name: "qrz.com", note: nil)
                    FileInLogbookToggle(id: "clublog", name: "Clublog", note: nil)
                    Text("The file is checked against the selected logbooks only.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// One logbook row of the File-In check selection.
private struct FileInLogbookToggle: View {
    let id: String
    let name: String
    let note: String?
    @EnvironmentObject private var settings: SettingsStore

    private var isOn: Binding<Bool> {
        Binding(
            get: { settings.settings.fileInCompareTargets.contains(id) },
            set: { on in
                var targets = settings.settings.fileInCompareTargets
                if on { targets.insert(id) } else { targets.remove(id) }
                settings.update(settings.settings.with(fileInCompareTargets: targets))
            }
        )
    }

    var body: some View {
        SettingsRow(title: name, subtitle: note) {
            Toggle("", isOn: isOn).labelsHidden()
        }
    }
}

// MARK: - TX channel (qrz.com)

/// The qrz.com TX channel: upload-queue status plus opt-in settings with the
/// API key stored in the Keychain (never in plaintext settings).
/// qrz.com channel page: status on top, settings below — one page, no
/// tabs (no history table to earn them; the live log lives once in
/// General → Diagnostics).
private struct QrzChannelDetailView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                QrzStatusSection()
                QrzSettingsView()
            }
            .padding(20)
        }
        .navigationTitle("Channel: qrz.com")
    }
}

/// Status block of the qrz.com page: dot, counters, description.
private struct QrzStatusSection: View {
    @EnvironmentObject private var fanout: FanoutStatusModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var conflict: QsoUploadUtilityMonitor
    @State private var keyCallsigns: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(statusText)
                    .font(.headline)
            }
            HStack(spacing: 6) {
                Text("\(fanout.pendingCount, format: .number.grouping(.never)) pending \u{00b7} \(fanout.uploadedCount, format: .number.grouping(.never)) uploaded")
                    .font(.callout)
                if fanout.failedCount > 0 {
                    Text("\u{00b7} \(fanout.failedCount, format: .number.grouping(.never)) failed")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            if !keyCallsigns.isEmpty {
                Text("Keys: \(keyCallsigns.joined(separator: ", "))")
                    .font(.callout)
                    .textSelection(.enabled)
            }
            Text("New QSOs are uploaded one by one, paced at about one per second. Transient failures stay pending and are retried with growing delay; a rejected key halts the queue.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            keyCallsigns = KeychainStore.qrzAPIKeyCallsigns()
        }
    }

    private var statusColor: Color {
        if !settings.settings.qrzEnabled { return .red }
        if keyCallsigns.isEmpty { return .red }
        if conflict.isRunning { return .red }
        return fanout.qrzAuthHalted ? .red : .green
    }

    private var statusText: String {
        if !settings.settings.qrzEnabled { return "Off" }
        if keyCallsigns.isEmpty { return "API key missing" }
        if conflict.isRunning { return "Uploads waiting \u{2014} QSO Upload Utility is running" }
        return fanout.qrzAuthHalted
            ? "Uploads halted \u{2014} check the API key"
            : "Uploading"
    }
}

private struct QrzSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var conflict: QsoUploadUtilityMonitor
    @EnvironmentObject private var fanout: FanoutStatusModel
    @State private var callText = ""
    @State private var keyText = ""
    @State private var keyCallsigns: [String] = []
    @State private var backfillConfirm: Int?
    @State private var showKey = false
    @State private var revealedKeys: Set<String> = []

    private var qrzEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.qrzEnabled },
            set: { enabled in
                // Arming is blocked while the rival uploader runs — the
                // engine would gate every upload anyway; the refusal plus
                // the red caption below explain why. Disarming is always
                // allowed.
                guard !enabled || !conflict.isRunning else {
                    BridgeLog.shared.info("qrz.com enable refused: QSO Upload Utility is running.")
                    return
                }
                // Backfill confirmation (26.12.2026): enabling with a
                // backlog asks first — the setting is written on confirm.
                let backfill = fanout.pendingBackfillCount(for: "qrz")
                if enabled, backfill > 0 {
                    backfillConfirm = backfill
                    return
                }
                settings.update(settings.settings.with(qrzEnabled: enabled))
            }
        )
    }

    var body: some View {
        // No own ScrollView — embedded below the status section on the
        // channel page, which owns the scrolling.
        VStack(alignment: .leading, spacing: 20) {
            SettingsCard(title: "Upload") {
                SettingsRow(title: "Upload new QSOs to qrz.com",
                            subtitle: "Opt-in. Requires a QRZ subscription with the \"XML Logbook Data\" feature. Every QSO is uploaded as its own INSERT call, paced at about one per second.") {
                    Toggle("", isOn: qrzEnabledBinding).labelsHidden()
                        .confirmationDialog(
                            "Backfill \(backfillConfirm ?? 0, format: .number.grouping(.never)) earlier QSO(s)?",
                            isPresented: Binding(
                                get: { backfillConfirm != nil },
                                set: { if !$0 { backfillConfirm = nil } }),
                            titleVisibility: .visible) {
                        Button("Backfill and enable") {
                            settings.update(settings.settings.with(qrzEnabled: true))
                            backfillConfirm = nil
                        }
                        Button("Cancel", role: .cancel) { backfillConfirm = nil }
                    } message: {
                        Text("Enabling qrz.com queues \(backfillConfirm ?? 0, format: .number.grouping(.never)) earlier QSO(s) the bridge has already seen — the backfill catches the logbook up.")
                    }
                }
                Text("The API key is picked per QSO by its station callsign — the call set in RUMlogNG (Settings → General → My callsign). Store a key for every callsign you operate.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if conflict.isRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("QSO Upload Utility is running — quit it before enabling uploads. Parallel runs would upload every QSO twice.")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Button("Quit QSO Upload Utility") {
                            conflict.requestQuit()
                        }
                        .controlSize(.small)
                    }
                }
            }
            SettingsCard(title: "API keys") {
                // One key per callsign: the QSO's STATION_CALLSIGN picks
                // its logbook key at upload time.
                HStack(spacing: 8) {
                    TextField("Callsign", text: $callText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 160)
                    if showKey {
                        TextField("API key", text: $keyText)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        SecureField("API key", text: $keyText)
                            .textFieldStyle(.roundedBorder)
                    }
                    Button {
                        showKey.toggle()
                    } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.plain)
                    .help(showKey ? "Hide API key" : "Show API key")
                    Button("Save") { saveKey() }
                        .disabled(!inputIsValid)
                }
                if keyCallsigns.isEmpty {
                    Text("No API key stored.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(keyCallsigns, id: \.self) { callsign in
                    HStack(spacing: 8) {
                        Label(callsign, systemImage: "lock.checkmark")
                            .font(.callout)
                        Spacer()
                        if revealedKeys.contains(callsign) {
                            Text(KeychainStore.loadQRZAPIKey(for: callsign) ?? "—")
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        Button {
                            if revealedKeys.contains(callsign) {
                                revealedKeys.remove(callsign)
                            } else {
                                revealedKeys.insert(callsign)
                            }
                        } label: {
                            Image(systemName: revealedKeys.contains(callsign) ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                        .help(revealedKeys.contains(callsign) ? "Hide key" : "Show key")
                        Button("Delete", role: .destructive) {
                            deleteKey(for: callsign)
                        }
                    }
                }
                Text("Callsigns are stored uppercase; the QSO's STATION_CALLSIGN selects the key at upload time. Keys live in the macOS Keychain (service \"PT7MS Bridge\") and never in plaintext settings. Find a key on qrz.com under Logbook, Settings, Logbook API.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { refreshKeys() }
    }

    private var inputIsValid: Bool {
        !callText.trimmingCharacters(in: .whitespaces).isEmpty
            && !keyText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func refreshKeys() {
        keyCallsigns = KeychainStore.qrzAPIKeyCallsigns()
    }

    private func saveKey() {
        let callsign = callText.trimmingCharacters(in: .whitespaces).uppercased()
        let key = keyText.trimmingCharacters(in: .whitespaces)
        guard !callsign.isEmpty, !key.isEmpty else { return }
        do {
            try KeychainStore.saveQRZAPIKey(key, for: callsign)
            callText = ""
            keyText = ""
            refreshKeys()
            BridgeLog.shared.info("QRZ API key saved to the Keychain for \(callsign).")
            // Key changes are not AppSettings mutations, but the engine must
            // react: clear an auth halt and re-offer pending records.
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        } catch {
            BridgeLog.shared.error("Failed to save QRZ API key: \(error.localizedDescription)")
        }
    }

    private func deleteKey(for callsign: String) {
        KeychainStore.deleteQRZAPIKey(for: callsign)
        refreshKeys()
        BridgeLog.shared.info("QRZ API key deleted for \(callsign).")
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }
}

// MARK: - Shared status-tab building blocks

/// Reusable bridge-log tail box (status tabs): reads the last lines of the
/// active bridge log and auto-scrolls to the newest line while visible
/// (task auto-cancels on disappear, ending the loop).
struct BridgeLogTailView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var logLines: [LogLine] = []

    struct LogLine: Identifiable, Equatable {
        let id: Int
        let text: String
        let isError: Bool
    }

    var body: some View {
        Group {
            if logLines.isEmpty {
                Text("No log lines yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(logLines) { line in
                                Text(line.text)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(line.isError ? Color.red : .primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                    // Newest line at the bottom; scroll there when new lines arrive
                    // (unchanged polls produce an equal array and do not scroll).
                    .onChange(of: logLines) { lines in
                        guard let last = lines.last else { return }
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
        // The tail loads on appear and refreshes while visible; the task
        // auto-cancels on disappear, ending the loop (review fix 23.12.2026:
        // these triggers were lost when the box was extracted from
        // QrzStatusTab, leaving the tail permanently empty).
        .onAppear { loadLogTail() }
        .task { await pollLogTail() }
    }

    /// Reads the last lines of the active bridge log (tail window keeps this
    /// cheap even for large logs).
    private func loadLogTail() {
        let url = settings.settings.bridgeLogURL
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }  // close errors on a read handle are inconsequential
            let size = try handle.seekToEnd()
            let offset = size > 8192 ? size - 8192 : 0
            try handle.seek(toOffset: offset)
            let data = handle.readDataToEndOfFile()
            var lines = String(decoding: data, as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: true)
            if offset > 0, !lines.isEmpty {
                lines.removeFirst()  // partial line cut by the tail window
            }
            logLines = lines.suffix(40).enumerated().map { index, line in
                // ID from text + position: rows keep their identity while the
                // window slides, identical lines at different positions stay
                // distinct.
                LogLine(id: String(line).hashValue ^ index,
                        text: String(line),
                        isError: line.contains("[ERROR]"))
            }
        } catch {
            logLines = [LogLine(id: 0, text: "Log unavailable: \(error.localizedDescription)", isError: true)]
        }
    }

    /// Refreshes the log tail while the tab is visible (task auto-cancels
    /// on disappear, ending the loop).
    private func pollLogTail() async {
        while true {
            loadLogTail()
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
                return
            }
        }
    }
}

/// clublog channel page: status on top, settings below — one page, no
/// tabs (no history table to earn them; the live log lives once in
/// General → Diagnostics).
private struct ClublogChannelDetailView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ClublogStatusSection()
                ClublogSettingsView()
            }
            .padding(20)
        }
        .navigationTitle("Channel: Clublog")
    }
}

/// Status block of the clublog page: dot, counters, description.
private struct ClublogStatusSection: View {
    @EnvironmentObject private var fanout: FanoutStatusModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var conflict: QsoUploadUtilityMonitor
    @State private var hasToken = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(statusText)
                    .font(.headline)
            }
            HStack(spacing: 6) {
                Text("\(fanout.clublogPendingCount, format: .number.grouping(.never)) pending \u{00b7} \(fanout.clublogUploadedCount, format: .number.grouping(.never)) uploaded")
                    .font(.callout)
                if fanout.clublogFailedCount > 0 {
                    Text("\u{00b7} \(fanout.clublogFailedCount, format: .number.grouping(.never)) failed")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            Text("New QSOs are uploaded one by one via the Clublog REST API, paced at about one per second. Transient failures stay pending and are retried with growing delay; a rejected token halts the queue.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            hasToken = KeychainStore.hasClubLogToken()
        }
    }

    private var statusColor: Color {
        if !settings.settings.clublogEnabled { return .red }
        if !hasToken { return .red }
        if conflict.isRunning { return .red }
        return fanout.clublogAuthHalted ? .red : .green
    }

    private var statusText: String {
        if !settings.settings.clublogEnabled { return "Off" }
        if !hasToken { return "API token missing" }
        if conflict.isRunning { return "Uploads waiting \u{2014} QSO Upload Utility is running" }
        return fanout.clublogAuthHalted
            ? "Uploads halted \u{2014} check the token"
            : "Uploading"
    }
}

private struct ClublogSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var conflict: QsoUploadUtilityMonitor
    @EnvironmentObject private var fanout: FanoutStatusModel
    @State private var tokenText = ""
    @State private var hasToken = false
    @State private var backfillConfirm: Int?
    @State private var showToken = false
    @State private var revealStoredToken = false
    @State private var storedTokenText: String?

    private var clublogEnabledBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.clublogEnabled },
            set: { enabled in
                // Arming is blocked while the rival uploader runs — the
                // engine would gate every upload anyway; the refusal plus
                // the red caption below explain why. Disarming is always
                // allowed.
                guard !enabled || !conflict.isRunning else {
                    BridgeLog.shared.info("Clublog enable refused: QSO Upload Utility is running.")
                    return
                }
                // Backfill confirmation (26.12.2026): enabling with a
                // backlog asks first — the setting is written on confirm.
                let backfill = fanout.pendingBackfillCount(for: "clublog")
                if enabled, backfill > 0 {
                    backfillConfirm = backfill
                    return
                }
                settings.update(settings.settings.with(clublogEnabled: enabled))
            }
        )
    }

    var body: some View {
        // No own ScrollView — embedded below the status section on the
        // channel page, which owns the scrolling.
        VStack(alignment: .leading, spacing: 20) {
            SettingsCard(title: "Upload") {
                SettingsRow(title: "Upload new QSOs to Clublog",
                            subtitle: "Opt-in. One QSO per REST call (INSERT only), paced above one per second. Enabling queues the QSOs the bridge has already seen for upload.") {
                    Toggle("", isOn: clublogEnabledBinding).labelsHidden()
                        .confirmationDialog(
                            "Backfill \(backfillConfirm ?? 0, format: .number.grouping(.never)) earlier QSO(s)?",
                            isPresented: Binding(
                                get: { backfillConfirm != nil },
                                set: { if !$0 { backfillConfirm = nil } }),
                            titleVisibility: .visible) {
                        Button("Backfill and enable") {
                            settings.update(settings.settings.with(clublogEnabled: true))
                            backfillConfirm = nil
                        }
                        Button("Cancel", role: .cancel) { backfillConfirm = nil }
                    } message: {
                        Text("Enabling Clublog queues \(backfillConfirm ?? 0, format: .number.grouping(.never)) earlier QSO(s) the bridge has already seen — the backfill catches the logbook up.")
                    }
                }
                if conflict.isRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("QSO Upload Utility is running — quit it before enabling uploads. Parallel runs would upload every QSO twice.")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Button("Quit QSO Upload Utility") {
                            conflict.requestQuit()
                        }
                        .controlSize(.small)
                    }
                }
            }
            SettingsCard(title: "API token") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if showToken {
                            TextField("API token (cl_\u{2026})", text: $tokenText)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            SecureField("API token (cl_\u{2026})", text: $tokenText)
                                .textFieldStyle(.roundedBorder)
                        }
                        Button {
                            showToken.toggle()
                        } label: {
                            Image(systemName: showToken ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                        .help(showToken ? "Hide API token" : "Show API token")
                        Button("Save") { saveToken() }
                            .disabled(tokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if hasToken {
                        HStack(spacing: 8) {
                            if revealStoredToken, let stored = storedTokenText {
                                Text(stored)
                                    .font(.callout)
                                    .textSelection(.enabled)
                            } else {
                                Text("\u{2026}\u{2026}\u{2026}\u{2026}\u{2026}\u{2026}\u{2026}\u{2026}")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                if revealStoredToken {
                                    revealStoredToken = false
                                    storedTokenText = nil
                                } else {
                                    storedTokenText = KeychainStore.loadClubLogToken()
                                    revealStoredToken = true
                                }
                            } label: {
                                Image(systemName: revealStoredToken ? "eye.slash" : "eye")
                            }
                            .buttonStyle(.plain)
                            .help(revealStoredToken ? "Hide stored token" : "Show stored token")
                            Button("Delete token", role: .destructive) {
                                deleteToken()
                            }
                        }
                    } else {
                        Text("No API token stored.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Text("Create the token on clublog.org under Settings \u{2192} API (a test-mode token works for trying it out: it passes all checks but stores nothing). The token serves every callsign on the account; the QSO's STATION_CALLSIGN selects the log. Tokens live in the macOS Keychain and never in plaintext settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { refreshToken() }
    }

    private func refreshToken() {
        hasToken = KeychainStore.hasClubLogToken()
        revealStoredToken = false
        storedTokenText = nil
    }

    private func saveToken() {
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        do {
            try KeychainStore.saveClubLogToken(token)
            tokenText = ""
            refreshToken()
            BridgeLog.shared.info("Clublog API token saved to the Keychain.")
            // Token changes are not AppSettings mutations, but the engine must
            // react: clear an auth halt and re-offer pending records.
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        } catch {
            BridgeLog.shared.error("Failed to save Clublog token: \(error.localizedDescription)")
        }
    }

    private func deleteToken() {
        KeychainStore.deleteClubLogToken()
        refreshToken()
        BridgeLog.shared.info("Club Log API token deleted.")
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }
}

// MARK: - TX target (RUMlogNG, informational)

/// RL colorcode → picker tone. RL renders its row colors theme-dependent
/// (dark palette in the dark theme, pastel palette in the light theme —
/// both measured on meno's display, 01.01.2027). The Bridge is always
/// light and does not track RL's theme (rejected as too complex,
/// 01.01.2027), so the picker shows a 3:1 per-channel mix of the dark
/// and light palettes (50/50 and 2:1 rendered too light — live checks,
/// 01.01.2027). Keys are sRGB hex values (0xRRGGBB) — the swatch row
/// takes them directly.
private let rumlogColorcodeHex: [Int: Int] = [
    1: 0x72655b,
    2: 0x4d6b90,
    3: 0x7b4c80,
    4: 0x8f4c8e,
    5: 0x528989,
    6: 0x567c5c,
    7: 0x89794a,
    8: 0x8e6b50,
    9: 0x8a504f,
]

/// sRGB hex (0xRRGGBB) → SwiftUI Color. Explicit .sRGB: the values are
/// sRGB definitions, and any detour through NSColor reinterprets them
/// as linear RGB and darkens everything (the "kackbraun bis schwarz"
/// finding, 31.12.2026).
private func rumlogSwatchColor(_ hex: Int) -> Color {
    Color(.sRGB,
          red: Double((hex >> 16) & 0xFF) / 255.0,
          green: Double((hex >> 8) & 0xFF) / 255.0,
          blue: Double(hex & 0xFF) / 255.0)
}

/// The colorcode picker as a plain field row — "Off" plus the nine
/// picker tones, the active code ringed. Deliberately not a menu
/// Picker: the macOS menu renderer tints NSMenuItem images and darkened
/// every swatch attempt (31.12.2026); plain SwiftUI shapes render
/// through the page pipeline and hit the sRGB values exactly.
private struct ColorcodePickerRow: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0...9, id: \.self) { code in
                ColorcodeSwatch(
                    code: code,
                    isSelected: settings.settings.rumlogColorcode == code
                ) {
                    settings.update(settings.settings.with(rumlogColorcode: code))
                }
            }
        }
    }
}

/// One colorcode field: "Off" (code 0) or a filled swatch in the code's
/// picker tone. The active field carries the accent ring — it replaces
/// the Picker selection checkmark.
private struct ColorcodeSwatch: View {
    let code: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if code == 0 {
                    Text("Off")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(rumlogSwatchColor(rumlogColorcodeHex[code] ?? 0x888888))
                        .frame(width: 14, height: 14)
                }
            }
            // Horizontal padding keeps the ring clear of the swatch fill —
            // a capsule hugging the fill hides the stroke behind it (only
            // top/bottom arcs stayed visible, live check 01.01.2027).
            .padding(.horizontal, code == 0 ? 6 : 3)
            .frame(height: 20)
            .background(
                Capsule()
                    .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.35),
                                  lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(code == 0 ? "Off" : "Color \(code)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The RUMlogNG TX channel page: live state, the fixed target identity
/// and the channel settings (autostart opt-in + the Automation
/// permission status — moved here from the Settings page, 30.12.2026).
private struct RumlogTargetView: View {
    @EnvironmentObject private var status: StatusModel
    @EnvironmentObject private var settings: SettingsStore

    private var autostartBinding: Binding<Bool> {
        Binding(
            get: { settings.settings.rumlogAutostart },
            set: { settings.update(settings.settings.with(rumlogAutostart: $0)) }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // The state header sits directly on the page — the same
                // pattern as the fldigi / N1MM UDP / UDP In status headers
                // (no card chrome around the dot + state line).
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(status.rumlogRunning && status.rumlogAutomationGranted != .some(false)
                                  ? Color.green : Color.red)
                            .frame(width: 10, height: 10)
                        Text("RUMlog \(status.rumlogHealth.stateText)")
                            .font(.headline)
                    }
                    HStack(spacing: 6) {
                        Text("\(status.pendingCount, format: .number.grouping(.never)) pending \u{00b7} \(status.importedCount, format: .number.grouping(.never)) imported")
                            .font(.callout)
                        if status.failedCount > 0 {
                            Text("\u{00b7} \(status.failedCount, format: .number.grouping(.never)) failed")
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    }
                }
                SettingsCard(title: "Settings") {
                    SettingsRow(title: "Keep RUMlogNG always active",
                                subtitle: "Automatically restarts RUMlogNG. Default off.") {
                        Toggle("", isOn: autostartBinding).labelsHidden()
                    }
                    SettingsRow(title: "Row color for imported QSOs",
                                subtitle: "Default off.") {
                        ColorcodePickerRow()
                    }
                    if status.rumlogRunning {
                        switch status.rumlogAutomationGranted {
                        case .some(true):
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(.green)
                                    .frame(width: 8, height: 8)
                                Text("RUMlogNG control permission: granted")
                            }
                        case .some(false):
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(.red)
                                        .frame(width: 8, height: 8)
                                    Text("RUMlogNG control permission: missing")
                                }
                                Text("System Settings → Privacy & Security → Automation → PT7MS Bridge → RUMlogNG.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("Open System Settings") {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .controlSize(.small)
                            }
                        case .none:
                            Text("Checking the RUMlogNG control permission…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("RUMlogNG is down — QSOs wait until it runs.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                SettingsCard(title: "Target") {
                    LabeledContent("Application:", value: "RUMlogNG (de.dl2rum.RUMlogNG)")
                }
            }
            .padding(20)
        }
        .navigationTitle("Target: RUMlogNG")
    }
}
