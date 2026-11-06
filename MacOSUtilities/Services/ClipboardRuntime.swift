import AppKit
import Foundation
import SwiftUI

@MainActor
final class ClipboardRuntime: ObservableObject {
    let store: ClipboardHistoryStore
    let longTermStore: LongTermClipboardStore
    let appController: ClipboardAppController
    let screenshotController: ScreenshotCaptureController
    let loginItemService: LoginItemService
    let keepAwakeService: KeepAwakeService
    let lidSleepOverrideService: LidSleepOverrideService
    let holdToPasteService: HoldToPasteService

    @Published private(set) var maxHistoryLength: Int
    @Published private(set) var hotKeyPresetRawValue: String
    @Published private(set) var keepAwakeEnabled: Bool
    @Published private(set) var holdToPasteEnabled: Bool
    @Published private(set) var repeatPasteWhileHolding: Bool

    private var isStarted = false
    private let captureHotKeyService = GlobalHotKeyService(signature: "MCUC", logName: "capture")
    private var didReportCaptureHotKeyFailure = false

    init() {
        self.store = ClipboardHistoryStore()
        self.longTermStore = LongTermClipboardStore()
        self.appController = ClipboardAppController()
        self.screenshotController = ScreenshotCaptureController()
        self.loginItemService = LoginItemService()
        self.keepAwakeService = KeepAwakeService()
        self.lidSleepOverrideService = LidSleepOverrideService()
        self.holdToPasteService = HoldToPasteService()

        let savedMaxLength = UserDefaults.standard.object(forKey: AppPreferenceKeys.maxHistoryLength) as? Int
        self.maxHistoryLength = ClipboardHistoryStore.clampedMaxHistoryLength(
            savedMaxLength ?? ClipboardHistoryStore.defaultMaxHistoryLength
        )

        let savedHotKey = UserDefaults.standard.string(forKey: AppPreferenceKeys.hotKeyPreset)
        if savedHotKey == "commandShiftV" {
            let migratedHotKey = HotKeyPreset.commandShiftC.rawValue
            self.hotKeyPresetRawValue = migratedHotKey
            UserDefaults.standard.set(migratedHotKey, forKey: AppPreferenceKeys.hotKeyPreset)
        } else if let savedHotKey, HotKeyPreset(rawValue: savedHotKey) != nil {
            self.hotKeyPresetRawValue = savedHotKey
        } else {
            self.hotKeyPresetRawValue = HotKeyPreset.commandShiftC.rawValue
        }

        self.keepAwakeEnabled = UserDefaults.standard.bool(forKey: AppPreferenceKeys.keepAwakeEnabled)
        self.holdToPasteEnabled = UserDefaults.standard.bool(forKey: AppPreferenceKeys.holdToPasteEnabled)
        self.repeatPasteWhileHolding = UserDefaults.standard.bool(forKey: AppPreferenceKeys.repeatPasteWhileHolding)
        self.keepAwakeService.onLowPowerModeEnabled = { [weak self] in
            self?.setKeepAwakeEnabled(false)
        }

        Task { @MainActor in
            start()
        }
    }

    var currentHotKeyPreset: HotKeyPreset {
        HotKeyPreset(rawValue: hotKeyPresetRawValue) ?? .commandShiftC
    }

    var maxHistoryLengthBinding: Binding<Int> {
        Binding {
            self.maxHistoryLength
        } set: { newValue in
            self.setMaxHistoryLength(newValue)
        }
    }

    var hotKeyPresetBinding: Binding<String> {
        Binding {
            self.hotKeyPresetRawValue
        } set: { newValue in
            self.setHotKeyPreset(rawValue: newValue)
        }
    }

    var openAtLoginBinding: Binding<Bool> {
        Binding {
            self.loginItemService.isEnabled
        } set: { isEnabled in
            self.loginItemService.setEnabled(isEnabled)
        }
    }

    var keepAwakeBinding: Binding<Bool> {
        Binding {
            self.keepAwakeEnabled
        } set: { isEnabled in
            self.setKeepAwakeEnabled(isEnabled)
        }
    }

    var closedLidBinding: Binding<Bool> {
        Binding {
            self.lidSleepOverrideService.isActive
        } set: { isEnabled in
            self.setClosedLidEnabled(isEnabled)
        }
    }

    var holdToPasteBinding: Binding<Bool> {
        Binding {
            self.holdToPasteEnabled
        } set: { isEnabled in
            self.setHoldToPasteEnabled(isEnabled)
        }
    }

    var repeatPasteWhileHoldingBinding: Binding<Bool> {
        Binding {
            self.repeatPasteWhileHolding
        } set: { isEnabled in
            self.setRepeatPasteWhileHolding(isEnabled)
        }
    }

    func start() {
        guard !isStarted else {
            return
        }

        isStarted = true
        store.updateMaxHistoryLength(maxHistoryLength)
        loginItemService.refresh()
        setKeepAwakeEnabled(keepAwakeEnabled)
        appController.configure(
            store: store,
            longTermStore: longTermStore,
            loginItemService: loginItemService,
            keepAwakeService: keepAwakeService,
            lidSleepOverrideService: lidSleepOverrideService,
            holdToPasteService: holdToPasteService,
            maxHistoryLength: maxHistoryLengthBinding,
            hotKeyPresetRawValue: hotKeyPresetBinding,
            keepAwakeEnabled: keepAwakeBinding,
            closedLidEnabled: closedLidBinding,
            holdToPasteEnabled: holdToPasteBinding,
            repeatPasteWhileHolding: repeatPasteWhileHoldingBinding
        )
        setRepeatPasteWhileHolding(repeatPasteWhileHolding)
        setHoldToPasteEnabled(holdToPasteEnabled)
        registerCaptureHotKey()
        UpdateService.shared.checkForUpdates(userInitiated: false)
    }

    func showPanel() {
        start()
        appController.showPanel()
    }

    func showScreenshotOverlay() {
        start()
        screenshotController.showOverlay()
    }

    func clearHistory() {
        store.clear()
    }

    func setMaxHistoryLength(_ value: Int) {
        let clampedValue = ClipboardHistoryStore.clampedMaxHistoryLength(value)
        guard maxHistoryLength != clampedValue else {
            return
        }

        maxHistoryLength = clampedValue
        UserDefaults.standard.set(clampedValue, forKey: AppPreferenceKeys.maxHistoryLength)
        store.updateMaxHistoryLength(clampedValue)
    }

    func setHotKeyPreset(rawValue: String) {
        let preset = HotKeyPreset(rawValue: rawValue) ?? .commandShiftC
        guard hotKeyPresetRawValue != preset.rawValue else {
            return
        }

        hotKeyPresetRawValue = preset.rawValue
        UserDefaults.standard.set(preset.rawValue, forKey: AppPreferenceKeys.hotKeyPreset)
        appController.updateHotKey(rawValue: preset.rawValue)
    }

    /// Keep Mac Awake. Turning it off also turns off closed-lid mode, which depends on it.
    func setKeepAwakeEnabled(_ enabled: Bool) {
        let isEnabled = enabled && keepAwakeService.start()
        if !isEnabled {
            keepAwakeService.stop()
            lidSleepOverrideService.disable()
        }

        keepAwakeEnabled = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: AppPreferenceKeys.keepAwakeEnabled)
    }

    /// Stay awake with the lid closed. Turning it on also turns on Keep Mac Awake.
    /// Turning it off leaves Keep Mac Awake as it is.
    func setClosedLidEnabled(_ enabled: Bool) {
        guard enabled else {
            lidSleepOverrideService.disable()
            return
        }

        let wasKeepAwakeEnabled = keepAwakeEnabled
        if !wasKeepAwakeEnabled {
            setKeepAwakeEnabled(true)
        }

        guard keepAwakeEnabled else {
            return
        }

        lidSleepOverrideService.enable()

        // Cancelled or not on power: undo the Keep Mac Awake we switched on for it.
        if !lidSleepOverrideService.isActive && !wasKeepAwakeEnabled {
            setKeepAwakeEnabled(false)
        }
    }

    func setHoldToPasteEnabled(_ enabled: Bool) {
        let isEnabled = appController.setHoldToPasteEnabled(enabled)
        holdToPasteEnabled = isEnabled
        UserDefaults.standard.set(isEnabled, forKey: AppPreferenceKeys.holdToPasteEnabled)
    }

    func setRepeatPasteWhileHolding(_ enabled: Bool) {
        repeatPasteWhileHolding = enabled
        holdToPasteService.setRepeatsWhileHeld(enabled)
        UserDefaults.standard.set(enabled, forKey: AppPreferenceKeys.repeatPasteWhileHolding)
    }

    private func registerCaptureHotKey() {
        let didRegister = captureHotKeyService.register(preset: CaptureHotKeyPreset.commandShiftX) { [weak self] in
            self?.showScreenshotOverlay()
        }

        if !didRegister {
            reportCaptureHotKeyFailure()
        }
    }

    private func reportCaptureHotKeyFailure() {
        guard !didReportCaptureHotKeyFailure else {
            return
        }

        didReportCaptureHotKeyFailure = true

        let alert = NSAlert()
        alert.messageText = "Capture Shortcut Unavailable"
        alert.informativeText = "MacOSUtilities could not register Command-Shift-X for Capture. Another app may already own that shortcut. Change or close the conflicting app, then restart MacOSUtilities."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        SystemAlertPresenter.run(alert)
    }
}
