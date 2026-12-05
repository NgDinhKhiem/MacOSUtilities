import AppKit
import Combine
import SwiftUI

private enum ClipboardSidePanelMetrics {
    static let screenInset: CGFloat = 16
    static let offscreenInset: CGFloat = 18
    static let showAnimationDuration = 0.22
    static let hideAnimationDuration = 0.16
    static let sidebarShowDuration = 0.24
    static let sidebarHideDuration = 0.18
    /// How far the sidebar starts tucked behind the popup before sliding out.
    static let sidebarSlideDistance: CGFloat = 48
}

private final class ClipboardHistorySidePanelWindow: NSPanel {
    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        true
    }
}

@MainActor
final class ClipboardPanelController: NSObject {
    private weak var store: ClipboardHistoryStore?
    private weak var longTermStore: LongTermClipboardStore?
    private weak var loginItemService: LoginItemService?
    private weak var keepAwakeService: KeepAwakeService?
    private weak var lidSleepOverrideService: LidSleepOverrideService?
    private weak var holdToPasteService: HoldToPasteService?
    private var maxHistoryLength: Binding<Int>?
    private var hotKeyPresetRawValue: Binding<String>?
    private var keepAwakeEnabled: Binding<Bool>?
    private var closedLidEnabled: Binding<Bool>?
    private var holdToPasteEnabled: Binding<Bool>?
    private var repeatPasteWhileHolding: Binding<Bool>?
    private var restore: ((ClipboardHistoryEntry) -> Void)?
    private var restoreLongTerm: ((LongTermClipboardEntry) -> Void)?

    private let panelState = ClipboardPanelState()
    private var panel: ClipboardHistorySidePanelWindow?
    private var hostingController: NSHostingController<ClipboardHistoryPanelView>?
    private var settingsPanel: ClipboardHistorySidePanelWindow?
    private var settingsHostingController: NSHostingController<ClipboardSettingsSidebarView>?
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var settingsVisibilityCancellable: AnyCancellable?

    override init() {
        super.init()

        // @Published emits in willSet; hop to the next main-queue turn so the new value
        // is stored before windows are shown or hidden.
        settingsVisibilityCancellable = panelState.$isShowingSettings
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isShowingSettings in
                self?.settingsVisibilityChanged(isShowingSettings)
            }
    }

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
        repeatPasteWhileHolding: Binding<Bool>,
        restore: @escaping (ClipboardHistoryEntry) -> Void,
        restoreLongTerm: @escaping (LongTermClipboardEntry) -> Void
    ) {
        self.store = store
        self.longTermStore = longTermStore
        self.loginItemService = loginItemService
        self.keepAwakeService = keepAwakeService
        self.lidSleepOverrideService = lidSleepOverrideService
        self.holdToPasteService = holdToPasteService
        self.maxHistoryLength = maxHistoryLength
        self.hotKeyPresetRawValue = hotKeyPresetRawValue
        self.keepAwakeEnabled = keepAwakeEnabled
        self.closedLidEnabled = closedLidEnabled
        self.holdToPasteEnabled = holdToPasteEnabled
        self.repeatPasteWhileHolding = repeatPasteWhileHolding
        self.restore = restore
        self.restoreLongTerm = restoreLongTerm
    }

    func togglePanel() {
        if panel?.isVisible == true {
            hidePanel()
        } else {
            showPanel()
        }
    }

    func hidePanel() {
        removeEventMonitors()
        panelState.isShowingPanel = false
        panelState.isShowingSettings = false
        hideSettingsPanel(animated: false)

        guard let panel, panel.isVisible else {
            return
        }

        let targetFrame = offscreenFrame(for: panel.frame, on: panel.screen ?? activeScreen())
        NSAnimationContext.runAnimationGroup { context in
            context.duration = ClipboardSidePanelMetrics.hideAnimationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(targetFrame, display: false)
        } completionHandler: { [weak panel] in
            panel?.orderOut(nil)
        }
    }

    private func settingsVisibilityChanged(_ isShowingSettings: Bool) {
        if isShowingSettings {
            showSettingsPanel()
        } else {
            hideSettingsPanel(animated: true)
        }
    }

    private func showSettingsPanel() {
        guard let panel, panel.isVisible,
              let store,
              let loginItemService,
              let keepAwakeService,
              let lidSleepOverrideService,
              let holdToPasteService,
              let maxHistoryLength,
              let hotKeyPresetRawValue,
              let keepAwakeEnabled,
              let closedLidEnabled,
              let holdToPasteEnabled,
              let repeatPasteWhileHolding else {
            return
        }

        let rootView = ClipboardSettingsSidebarView(
            store: store,
            panelState: panelState,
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
        )

        let settingsPanel = settingsPanel ?? makeSettingsPanel()
        if let settingsHostingController {
            settingsHostingController.rootView = rootView
        } else {
            let hostingController = NSHostingController(rootView: rootView)
            hostingController.sizingOptions = []
            settingsPanel.contentViewController = hostingController
            settingsHostingController = hostingController
        }

        let finalFrame = settingsFrame(beside: panel.frame)

        // Start tucked behind the popup's left edge (or from wherever a hide left it).
        if !settingsPanel.isVisible {
            settingsPanel.setFrame(tuckedFrame(for: finalFrame), display: false)
            settingsPanel.alphaValue = 0
        }

        // A child window follows the popup without the popup's own frame ever changing.
        // Ordered below so the part still tucked in stays hidden behind the popup.
        if settingsPanel.parent !== panel {
            panel.addChildWindow(settingsPanel, ordered: .below)
        }
        settingsPanel.orderFront(nil)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = ClipboardSidePanelMetrics.sidebarShowDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            settingsPanel.animator().setFrame(finalFrame, display: true)
            settingsPanel.animator().alphaValue = 1
        }
    }

    private func tuckedFrame(for frame: NSRect) -> NSRect {
        frame.offsetBy(dx: ClipboardSidePanelMetrics.sidebarSlideDistance, dy: 0)
    }

    private func hideSettingsPanel(animated: Bool) {
        guard let settingsPanel, settingsPanel.isVisible else {
            return
        }

        let detach = { [weak self, weak settingsPanel] in
            guard let settingsPanel, self?.panelState.isShowingSettings != true else {
                return
            }

            settingsPanel.parent?.removeChildWindow(settingsPanel)
            settingsPanel.orderOut(nil)
            settingsPanel.alphaValue = 1
        }

        guard animated else {
            detach()
            return
        }

        let targetFrame: NSRect
        if let panel {
            targetFrame = tuckedFrame(for: settingsFrame(beside: panel.frame))
        } else {
            targetFrame = tuckedFrame(for: settingsPanel.frame)
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = ClipboardSidePanelMetrics.sidebarHideDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            settingsPanel.animator().setFrame(targetFrame, display: true)
            settingsPanel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                detach()
            }
        }
    }

    private func makeSettingsPanel() -> ClipboardHistorySidePanelWindow {
        let settingsPanel = ClipboardHistorySidePanelWindow(
            contentRect: NSRect(origin: .zero, size: settingsSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        configureFloating(settingsPanel)
        self.settingsPanel = settingsPanel
        return settingsPanel
    }

    private var settingsSize: NSSize {
        NSSize(
            width: ClipboardPanelLayout.settingsSidebarWidth,
            height: ClipboardPanelLayout.mainSize.height
        )
    }

    private func settingsFrame(beside panelFrame: NSRect) -> NSRect {
        NSRect(
            x: panelFrame.minX - ClipboardPanelLayout.sidebarSpacing - settingsSize.width,
            y: panelFrame.maxY - settingsSize.height,
            width: settingsSize.width,
            height: settingsSize.height
        )
    }

    private func isOwnWindow(_ window: NSWindow?) -> Bool {
        guard let window else {
            return false
        }

        return window === panel || window === settingsPanel
            || (panel?.isVisible == true && panelState.selectedTab == .authCodes && window is NSOpenPanel)
            || window.sheetParent.map { isOwnWindow($0) } == true
    }

    private func showPanel() {
        guard let store,
              let longTermStore,
              let loginItemService,
              let keepAwakeService,
              let lidSleepOverrideService,
              let holdToPasteService,
              let maxHistoryLength,
              let hotKeyPresetRawValue,
              let keepAwakeEnabled,
              let holdToPasteEnabled,
              let repeatPasteWhileHolding else {
            return
        }

        switch panelState.selectedTab {
        case .history:
            store.selectFirst()
        case .longTerm:
            longTermStore.selectFirst()
        case .authCodes:
            break
        }

        let rootView = ClipboardHistoryPanelView(
            store: store,
            longTermStore: longTermStore,
            panelState: panelState,
            loginItemService: loginItemService,
            keepAwakeService: keepAwakeService,
            lidSleepOverrideService: lidSleepOverrideService,
            holdToPasteService: holdToPasteService,
            maxHistoryLength: maxHistoryLength,
            hotKeyPresetRawValue: hotKeyPresetRawValue,
            keepAwakeEnabled: keepAwakeEnabled,
            holdToPasteEnabled: holdToPasteEnabled,
            repeatPasteWhileHolding: repeatPasteWhileHolding,
            dismiss: { [weak self] in
                self?.hidePanel()
            },
            restore: { [weak self] entry in
                self?.restore?(entry)
            },
            restoreLongTerm: { [weak self] entry in
                self?.restoreLongTerm?(entry)
            }
        )

        let panel = panel ?? makePanel()
        if let hostingController {
            hostingController.rootView = rootView
        } else {
            let hostingController = NSHostingController(rootView: rootView)
            hostingController.sizingOptions = []
            panel.contentViewController = hostingController
            self.hostingController = hostingController
        }

        let screen = activeScreen()
        let finalFrame = visibleFrame(on: screen)
        let startFrame = offscreenFrame(for: finalFrame, on: screen)

        panel.setFrame(startFrame, display: false)
        panelState.isShowingPanel = true
        activate(panel)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = ClipboardSidePanelMetrics.showAnimationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(finalFrame, display: true)
        }

        installEventMonitors()
    }

    private func makePanel() -> ClipboardHistorySidePanelWindow {
        let panel = ClipboardHistorySidePanelWindow(
            contentRect: NSRect(origin: .zero, size: ClipboardPanelLayout.mainSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        configureFloating(panel)
        self.panel = panel
        return panel
    }

    private func configureFloating(_ panel: ClipboardHistorySidePanelWindow) {
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = false
        panel.worksWhenModal = true
        panel.delegate = self
    }

    private func activate(_ panel: ClipboardHistorySidePanelWindow) {
        NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        // Accessory apps can finish activation after the hotkey callback returns.
        DispatchQueue.main.async { [weak panel] in
            guard let panel, panel.isVisible else {
                return
            }

            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func activeScreen() -> NSScreen {
        if let screen = NSApp.keyWindow?.screen {
            return screen
        }

        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return screen
        }

        guard let fallbackScreen = NSScreen.main ?? NSScreen.screens.first else {
            fatalError("No screen is available for clipboard panel presentation.")
        }

        return fallbackScreen
    }

    private func visibleFrame(on screen: NSScreen) -> NSRect {
        let visibleFrame = screen.visibleFrame
        let size = ClipboardPanelLayout.mainSize
        let x = visibleFrame.maxX - size.width - ClipboardSidePanelMetrics.screenInset
        let y = visibleFrame.maxY - size.height - ClipboardSidePanelMetrics.screenInset

        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func offscreenFrame(for frame: NSRect, on screen: NSScreen) -> NSRect {
        var offscreenFrame = frame
        offscreenFrame.origin.x = screen.visibleFrame.maxX + ClipboardSidePanelMetrics.offscreenInset
        return offscreenFrame
    }

    private func installEventMonitors() {
        removeEventMonitors()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.handleKeyDown(event) == true {
                return nil
            }

            return event
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if self?.shouldHideForLocalMouseEvent(event) == true {
                self?.hidePanel()
            }

            return event
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                if self?.shouldHideForGlobalMouseEvent() == true {
                    self?.hidePanel()
                }
            }
        }
    }

    private func removeEventMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }

        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }

        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
    }

    private func shouldHideForLocalMouseEvent(_ event: NSEvent) -> Bool {
        guard let panel, panel.isVisible else {
            return false
        }

        if isOwnWindow(event.window) { return false }
        return !containsInOwnWindows(screenLocation(for: event))
    }

    private func shouldHideForGlobalMouseEvent() -> Bool {
        guard let panel, panel.isVisible else {
            return false
        }

        if panel.attachedSheet != nil || settingsPanel?.attachedSheet != nil
            || (NSApp.modalWindow is NSOpenPanel && panelState.selectedTab == .authCodes) {
            return false
        }
        return !containsInOwnWindows(NSEvent.mouseLocation)
    }

    private func containsInOwnWindows(_ point: NSPoint) -> Bool {
        if panel?.frame.contains(point) == true {
            return true
        }

        guard let settingsPanel, settingsPanel.isVisible else {
            return false
        }

        return settingsPanel.frame.contains(point)
    }

    private func screenLocation(for event: NSEvent) -> NSPoint {
        guard let eventWindow = event.window else {
            return NSEvent.mouseLocation
        }

        return eventWindow.convertToScreen(
            NSRect(origin: event.locationInWindow, size: .zero)
        ).origin
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let store, event.window === panel || event.window === settingsPanel else {
            return false
        }

        if NSApp.keyWindow?.firstResponder is NSTextView {
            return false
        }

        switch event.keyCode {
        case 53:
            if panelState.isShowingSettings {
                panelState.isShowingSettings = false
            } else {
                hidePanel()
            }
            return true
        case 125:
            switch panelState.selectedTab {
            case .history:
                store.selectNext()
            case .longTerm:
                longTermStore?.selectNext()
            case .authCodes:
                return false
            }
            return true
        case 126:
            switch panelState.selectedTab {
            case .history:
                store.selectPrevious()
            case .longTerm:
                longTermStore?.selectPrevious()
            case .authCodes:
                return false
            }
            return true
        case 36, 76:
            switch panelState.selectedTab {
            case .history:
                if let selectedEntry = store.selectedEntry {
                    restore?(selectedEntry)
                }
            case .longTerm:
                if let selectedEntry = longTermStore?.selectedEntry {
                    restoreLongTerm?(selectedEntry)
                }
            case .authCodes:
                return false
            }
            return true
        case 18:
            panelState.selectedTab = .history
            store.selectFirst()
            return true
        case 19:
            panelState.selectedTab = .longTerm
            longTermStore?.selectFirst()
            return true
        case 20:
            panelState.selectedTab = .authCodes
            return true
        default:
            return false
        }
    }
}

extension ClipboardPanelController: NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        guard isOwnWindow(notification.object as? NSWindow) else {
            return
        }

        // Key moving between the popup and its settings sidebar is not a focus loss.
        // Check on the next turn, once AppKit has assigned the new key window.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isOwnWindow(NSApp.keyWindow) else {
                return
            }

            self.panelState.isShowingSettings = false
        }
    }
}
