import AppKit
import Carbon.HIToolbox

/// The global hotkey (⌃⌥B, fixed — design doc "Globaler Hotkey",
/// 29.12.2026): opens the Bridge window from any app. Carbon
/// `RegisterEventHotKey` — no dependency, no recorder (the combination is
/// a constant; the settings toggle switches it on/off, and if another app
/// owns ⌃⌥B the registration error surfaces in the Settings card).
///
/// The Carbon event handler is a C callback and cannot capture context —
/// it posts a static notification the controller observes. Re-registration
/// follows the settings toggle live (`.settingsChanged`).
@MainActor
final class GlobalHotkeyController: ObservableObject {

    static let shared = GlobalHotkeyController()
    static let hotkeyPressed = Notification.Name("globalHotkeyPressed")

    /// The fixed default: Control + Option + B.
    private static let keyCode = UInt32(kVK_ANSI_B)
    private static let modifiers = UInt32(controlKey | optionKey)
    private static let hotKeySignature = OSType(0x50_54_37_4D)  // 'PT7M'

    /// Registration failure for the Settings card (e.g. ⌃⌥B already owned
    /// by another app). nil while registered or disabled.
    @Published var registrationError: String?

    /// Opens the main window — captured from the SwiftUI environment when
    /// the window is created (a closed Window scene needs `openWindow` to
    /// come back).
    var openMainWindow: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private static var handlerInstalled = false

    private init() {
        NotificationCenter.default.addObserver(
            forName: Self.hotkeyPressed, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.activate() }
        }
        NotificationCenter.default.addObserver(
            forName: .settingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// Installs the Carbon handler once and (re)registers per the settings
    /// toggle. Called at launch and on every settings change.
    func refresh() {
        Self.installHandler()
        unregister()
        if SettingsStore.shared.settings.hotkeyEnabled {
            register()
        } else {
            registrationError = nil
        }
    }

    private static func installHandler() {
        guard !handlerInstalled else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
            NotificationCenter.default.post(name: GlobalHotkeyController.hotkeyPressed,
                                            object: nil)
            return noErr
        }, 1, &eventType, nil, nil)
        handlerInstalled = true
    }

    private func register() {
        var hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: 1)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(Self.keyCode, Self.modifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        switch status {
        case noErr:
            hotKeyRef = ref
            registrationError = nil
        case OSStatus(eventHotKeyExistsErr):
            hotKeyRef = nil
            registrationError = "⌃⌥B is already in use by another app — the hotkey stays off."
        default:
            hotKeyRef = nil
            registrationError = "Hotkey registration failed (OSStatus \(status))."
        }
        if let registrationError {
            BridgeLog.shared.error("Global hotkey: \(registrationError)")
        } else {
            BridgeLog.shared.info("Global hotkey: ⌃⌥B registered.")
        }
    }

    private func unregister() {
        guard let hotKeyRef else { return }
        UnregisterEventHotKey(hotKeyRef)
        self.hotKeyRef = nil
    }

    /// Releases the OS registration at shutdown (the registration dies
    /// with the process anyway — this keeps the teardown explicit).
    func unregisterForShutdown() {
        unregister()
    }

    private func activate() {
        NSApp.activate(ignoringOtherApps: true)
        openMainWindow?()
    }
}