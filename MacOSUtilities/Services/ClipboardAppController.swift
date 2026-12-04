import SwiftUI

@MainActor
final class ClipboardAppController: ObservableObject {
    private let monitor = PasteboardMonitor()
    private let hotKeyService = GlobalHotKeyService(signature: "MCUH", logName: "clipboard history")
    private let panelController = ClipboardPanelController()
    private let pastePickerController = ClipboardPastePickerController()

    private weak var store: ClipboardHistoryStore?
    private weak var longTermStore: LongTermClipboardStore?
    private weak var loginItemService: LoginItemService?
    private weak var holdToPasteService: HoldToPasteService?
    private var isConfigured = false
    private var registeredHotKeyRawValue: String?
    private var didReportHotKeyFailure = false

    func configure(
        store: ClipboardHistoryStore,
        longTermStore: LongTermClipboardStore,
        loginItemService: LoginItemService,
        keepAwakeService: KeepAwakeService,
        lidSleepOverrideService: LidSleepOverrideService,
        holdToPasteService: HoldToPasteService,
        maxHistoryLength: Binding<Int>,
        hotKeyPresetRawValue: Binding<String>,
        keepAwakeEnabled: Binding<Bool>,
        closedLidEnabled: Binding<Bool>,
        holdToPasteEnabled: Binding<Bool>,
        repeatPasteWhileHolding: Binding<Bool>
    ) {
        self.store = store
        self.longTermStore = longTermStore
        self.loginItemService = loginItemService
        self.holdToPasteService = holdToPasteService

        store.updateMaxHistoryLength(maxHistoryLength.wrappedValue)
        panelController.configure(
            store: store,
            longTermStore: longTermStore,
            loginItemService: loginItemService,
            keepAwakeService: keepAwakeService,
            lidSleepOverrideService: lidSleepOverrideService,
            holdToPasteService: holdToPasteService,
            maxHistoryLength: maxHistoryLength,
            hotKeyPresetRawValue: hotKeyPresetRawValue,
            keepAwakeEnabled: keepAwakeEnabled,
            closedLidEnabled: closedLidEnabled,
            holdToPasteEnabled: holdToPasteEnabled,
            repeatPasteWhileHolding: repeatPasteWhileHolding
        ) { [weak self] entry in
            self?.restore(entry)
        } restoreLongTerm: { [weak self] entry in
            self?.restoreLongTerm(entry)
        }
        pastePickerController.configure(store: store, longTermStore: longTermStore)
        holdToPasteService.configure(
            presentPicker: { [weak self] in
                self?.pastePickerController.show()
            },
            dismissPicker: { [weak self] in
                self?.pastePickerController.hide()
            },
            moveSelection: { [weak self] direction in
                self?.pastePickerController.moveSelection(by: direction)
            },
            moveTab: { [weak self] direction in
                self?.pastePickerController.moveTab(by: direction)
            },
            selectedCandidate: { [weak self] in
                self?.pastePickerController.selectedCandidate
            }
        )

        if !isConfigured {
            monitor.start(store: store)
            isConfigured = true
        }

        updateHotKey(rawValue: hotKeyPresetRawValue.wrappedValue)
    }

    func updateHotKey(rawValue: String) {
        guard registeredHotKeyRawValue != rawValue else {
            return
        }

        let preset = HotKeyPreset(rawValue: rawValue) ?? .commandShiftC
        let didRegister = hotKeyService.register(preset: preset) { [weak self] in
            self?.showPanel()
        }

        if didRegister {
            registeredHotKeyRawValue = preset.rawValue
            didReportHotKeyFailure = false
        } else {
            registeredHotKeyRawValue = nil
            reportHotKeyFailure(preset)
        }
    }

    func showPanel() {
        panelController.togglePanel()
    }

    @discardableResult
    func setHoldToPasteEnabled(_ enabled: Bool) -> Bool {
        guard let holdToPasteService else {
            return false
        }

        if enabled {
            return holdToPasteService.start()
        }

        holdToPasteService.stop()
        return false
    }

    private func restore(_ entry: ClipboardHistoryEntry) {
        guard let store else {
            return
        }

        if store.restoreToSystemClipboard(entry) {
            panelController.hidePanel()
        }
    }

    private func restoreLongTerm(_ entry: LongTermClipboardEntry) {
        guard let longTermStore else {
            return
        }

        if longTermStore.restoreToSystemClipboard(entry) {
            panelController.hidePanel()
        }
    }

    private func reportHotKeyFailure(_ preset: HotKeyPreset) {
        guard !didReportHotKeyFailure else {
            return
        }

        didReportHotKeyFailure = true

        let alert = NSAlert()
        alert.messageText = "Clipboard Shortcut Unavailable"
        alert.informativeText = "MacOSUtilities could not register \(preset.displayName) for Clipboard. Another app or system shortcut may already own it. Choose another preset in settings or close the conflicting shortcut owner, then restart MacOSUtilities."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        SystemAlertPresenter.run(alert)
    }
}
