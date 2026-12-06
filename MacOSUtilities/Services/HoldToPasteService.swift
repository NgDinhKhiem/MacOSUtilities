import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

@MainActor
final class HoldToPasteService: ObservableObject {
    @Published private(set) var statusMessage: String?

    private let eventTap = HoldToPasteHotKeyMonitor()
    private var presentPicker: (() -> Void)?
    private var dismissPicker: (() -> Void)?
    private var moveSelection: ((Int) -> Void)?
    private var moveTab: ((Int) -> Void)?
    private var selectedCandidate: (() -> ClipboardPastePickerCandidate?)?
    private var didRequestAccessibilityPermission = false
    private var didRequestInputMonitoringPermission = false
    private var pendingRepeatPasteWorkItem: DispatchWorkItem?
    private var didScheduleRepeatPaste = false
    private var restoreAuthClipboard: (() -> Void)?
    private var authClipboardCleanup: DispatchWorkItem?

    init() {
        eventTap.onHoldBegan = { [weak self] in
            Task { @MainActor in
                self?.didScheduleRepeatPaste = false
                self?.presentPicker?()
            }
        }
        eventTap.onMoveSelection = { [weak self] direction in
            Task { @MainActor in
                self?.moveSelection?(direction)
            }
        }
        eventTap.onMoveTab = { [weak self] direction in
            Task { @MainActor in
                self?.moveTab?(direction)
            }
        }
        eventTap.onConfirm = { [weak self] targetApplication in
            Task { @MainActor in
                self?.finishPaste(into: targetApplication)
            }
        }
        eventTap.onRepeatPaste = { [weak self] targetApplication in
            Task { @MainActor in
                self?.pasteSelectedItem(into: targetApplication, dismissingPicker: false)
            }
        }
        eventTap.onCancel = { [weak self] in
            Task { @MainActor in
                self?.cancelPendingRepeatPaste()
                self?.dismissPicker?()
            }
        }
        eventTap.onQuickPaste = { [weak self] targetApplication in
            Task { @MainActor in
                self?.sendCommandV(to: targetApplication)
            }
        }
    }

    func configure(
        presentPicker: @escaping () -> Void,
        dismissPicker: @escaping () -> Void,
        moveSelection: @escaping (Int) -> Void,
        moveTab: @escaping (Int) -> Void,
        selectedCandidate: @escaping () -> ClipboardPastePickerCandidate?
    ) {
        self.presentPicker = presentPicker
        self.dismissPicker = dismissPicker
        self.moveSelection = moveSelection
        self.moveTab = moveTab
        self.selectedCandidate = selectedCandidate
    }

    func setRepeatsWhileHeld(_ enabled: Bool) {
        eventTap.repeatsWhileHeld = enabled
    }

    @discardableResult
    func start() -> Bool {
        guard !eventTap.isRunning else {
            return true
        }

        guard ensureAccessibilityPermission() else {
            statusMessage = "Allow Accessibility to paste into the active app."
            return false
        }

        // The tap needs Input Monitoring. Ask once, but don't block: hotkeys work without it.
        if !CGPreflightListenEventAccess(), !didRequestInputMonitoringPermission {
            didRequestInputMonitoringPermission = true
            CGRequestListenEventAccess()
        }

        guard eventTap.start() else {
            statusMessage = "Command-Shift-V is in use by another app."
            return false
        }

        statusMessage = nil
        return true
    }

    func stop() {
        eventTap.stop()
        cancelPendingRepeatPaste()
        cleanUpAuthClipboard()
        dismissPicker?()
        statusMessage = nil
    }

    private func finishPaste(into targetApplication: NSRunningApplication?) {
        if let id = selectedCandidate?()?.authAccountID {
            cancelPendingRepeatPaste()
            dismissPicker?()
            pasteAuthCode(for: id, into: targetApplication)
        } else if didScheduleRepeatPaste {
            cancelPendingRepeatPaste()
            dismissPicker?()
        } else {
            pasteSelectedItem(into: targetApplication, dismissingPicker: true)
        }
    }

    private func pasteSelectedItem(
        into targetApplication: NSRunningApplication?,
        dismissingPicker: Bool
    ) {
        let candidate = selectedCandidate?()
        guard candidate?.authAccountID == nil else { return }
        guard let items = candidate?.items, !items.isEmpty else {
            if dismissingPicker {
                dismissPicker?()
                sendCommandV(to: targetApplication)
            }
            return
        }

        if dismissingPicker {
            dismissPicker?()
        }
        guard SystemPasteboard().writeStoredItems(items) else {
            NSSound.beep()
            return
        }

        if !dismissingPicker {
            didScheduleRepeatPaste = true
        }
        sendCommandV(to: targetApplication, cancelsWhenHoldEnds: !dismissingPicker)
    }

    private func pasteAuthCode(for id: UUID, into targetApplication: NSRunningApplication?) {
        guard let targetApplication, targetApplication.isActive,
              let code = AuthenticatorStore.shared.code(for: id)?.value,
              targetApplication.isActive else {
            NSSound.beep()
            return
        }

        cleanUpAuthClipboard()
        let pasteboard = SystemPasteboard()
        let previousItems = pasteboard.readStoredItems()
        let didWrite = pasteboard.writeAuthCode(code)
        let changeCount = pasteboard.changeCount
        guard didWrite else {
            pasteboard.restore(previousItems, ifUnchangedSince: changeCount)
            NSSound.beep()
            return
        }

        restoreAuthClipboard = {
            pasteboard.restore(previousItems, ifUnchangedSince: changeCount)
        }
        let cleanup = DispatchWorkItem { [weak self] in self?.cleanUpAuthClipboard() }
        authClipboardCleanup = cleanup
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: cleanup)

        sendCommandV(to: targetApplication, onlyIf: {
            targetApplication.isActive && pasteboard.changeCount == changeCount
        })
    }

    private func cleanUpAuthClipboard() {
        authClipboardCleanup?.cancel()
        authClipboardCleanup = nil
        restoreAuthClipboard?()
        restoreAuthClipboard = nil
    }

    private func ensureAccessibilityPermission() -> Bool {
        guard !AXIsProcessTrusted() else {
            return true
        }

        if !didRequestAccessibilityPermission {
            didRequestAccessibilityPermission = true
            AXIsProcessTrustedWithOptions([
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
            ] as CFDictionary)
        }

        return false
    }

    private func sendCommandV(
        to targetApplication: NSRunningApplication?,
        cancelsWhenHoldEnds: Bool = false,
        onlyIf shouldSend: (() -> Bool)? = nil
    ) {
        if shouldSend == nil, targetApplication?.isActive == false {
            targetApplication?.activate(options: [.activateAllWindows])
        }

        // Give the pasteboard server and foreground app time to settle before typing.
        let workItem = DispatchWorkItem {
            guard shouldSend?() != false else { return }
            let source = CGEventSource(stateID: .hidSystemState)
            let commandDown = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(kVK_Command),
                keyDown: true
            )
            let keyDown = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(kVK_ANSI_V),
                keyDown: true
            )
            let keyUp = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(kVK_ANSI_V),
                keyDown: false
            )
            let commandUp = CGEvent(
                keyboardEventSource: source,
                virtualKey: CGKeyCode(kVK_Command),
                keyDown: false
            )

            for (event, flags) in [
                (commandDown, CGEventFlags()),
                (keyDown, .maskCommand),
                (keyUp, .maskCommand),
                (commandUp, CGEventFlags())
            ] {
                event?.flags = flags
                event?.setIntegerValueField(
                    .eventSourceUserData,
                    value: HoldToPasteHotKeyMonitor.syntheticEventMarker
                )
                event?.post(tap: .cghidEventTap)
            }
        }

        if cancelsWhenHoldEnds {
            pendingRepeatPasteWorkItem?.cancel()
            pendingRepeatPasteWorkItem = workItem
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: workItem)
    }

    private func cancelPendingRepeatPaste() {
        pendingRepeatPasteWorkItem?.cancel()
        pendingRepeatPasteWorkItem = nil
    }
}


/// Detects holding Command-Shift-V, with two input paths.
///
/// An event tap is the primary path: it swallows the keys, so the picker's arrow keys never
/// clash with other apps' Command-Shift-Arrow shortcuts. Taps go blind while a password field is
/// focused (Secure Event Input), so Command-Shift-V is also a system hotkey, which still delivers
/// press and release there. Navigation hotkeys are registered only while the picker is open and
/// the tap can't see keys.
final class HoldToPasteHotKeyMonitor {
    var onHoldBegan: (() -> Void)?
    var onMoveSelection: ((Int) -> Void)?
    var onMoveTab: ((Int) -> Void)?
    var onConfirm: ((NSRunningApplication?) -> Void)?
    var onRepeatPaste: ((NSRunningApplication?) -> Void)?
    var onCancel: (() -> Void)?
    var onQuickPaste: ((NSRunningApplication?) -> Void)?

    private(set) var isRunning = false
    var repeatsWhileHeld = false

    private enum Key: UInt32, CaseIterable {
        case paste = 40
        case up
        case down
        case left
        case right
        case escape

        static let navigation: [Key] = [.up, .down, .left, .right, .escape]

        var keyCode: UInt32 {
            switch self {
            case .paste: return UInt32(kVK_ANSI_V)
            case .up: return UInt32(kVK_UpArrow)
            case .down: return UInt32(kVK_DownArrow)
            case .left: return UInt32(kVK_LeftArrow)
            case .right: return UInt32(kVK_RightArrow)
            case .escape: return UInt32(kVK_Escape)
            }
        }
    }

    static let syntheticEventMarker: Int64 = 1_297_036_624
    private static let signature: OSType = 0x4D43_4850 // "MCHP"
    private static let holdDelay: TimeInterval = 0.35
    private static let pollInterval: TimeInterval = 0.03

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [Key: EventHotKeyRef] = [:]
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var holdWorkItem: DispatchWorkItem?
    private var repeatWorkItem: DispatchWorkItem?
    private var pollTimer: Timer?
    private var releasedSampleCount = 0
    private var isPollingReliable = false
    private var isTrackingCommandShiftV = false
    private var isPickerVisible = false
    private var suppressNextVKeyUp = false
    private var targetApplication: NSRunningApplication?

    func start() -> Bool {
        guard !isRunning else {
            return true
        }

        guard installEventHandler() else {
            return false
        }

        guard register(.paste) else {
            // Another app owns Command-Shift-V.
            removeEventHandler()
            return false
        }

        // Optional: without Input Monitoring the hotkeys alone still work.
        startEventTap()
        isRunning = true
        return true
    }

    func stop() {
        resetTracking(suppressVKeyUp: false)
        stopEventTap()
        unregisterAll()
        removeEventHandler()
        isRunning = false
    }

    // MARK: - Hotkey events

    private func handle(key: Key, isPressed: Bool) {
        switch key {
        case .paste:
            isPressed ? handlePastePressed() : handlePasteReleased()
        case .up, .down, .left, .right, .escape:
            guard isPressed, isPickerVisible else {
                return
            }

            switch key {
            case .up: onMoveSelection?(-1)
            case .down: onMoveSelection?(1)
            case .left: onMoveTab?(-1)
            case .right: onMoveTab?(1)
            case .escape: cancelTracking()
            case .paste: break
            }
        }
    }

    private func handlePastePressed() {
        // Hotkeys can repeat while held; one hold is one gesture.
        guard !isTrackingCommandShiftV else {
            return
        }

        suppressNextVKeyUp = false
        beginTracking()
    }

    private func handlePasteReleased() {
        if isTrackingCommandShiftV {
            finishTracking()
        } else if suppressNextVKeyUp {
            suppressNextVKeyUp = false
        }
    }

    // MARK: - Hold tracking

    private func beginTracking() {
        isTrackingCommandShiftV = true
        isPickerVisible = false
        targetApplication = NSWorkspace.shared.frontmostApplication

        // V is physically down right now. If polling can't see that, it is blind in this
        // context, so rely on the hotkey's own key-up instead of polling.
        isPollingReliable = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_ANSI_V))
        startPollingIfNeeded()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isTrackingCommandShiftV else {
                return
            }

            self.isPickerVisible = true
            self.registerFallbackNavigationIfNeeded()
            self.onHoldBegan?()
            self.scheduleRepeatPaste()
        }
        holdWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: workItem)
    }

    private func finishTracking(suppressVKeyUp: Bool = false) {
        let shouldConfirmPicker = isPickerVisible
        let targetApplication = targetApplication
        resetTracking(suppressVKeyUp: suppressVKeyUp)

        if shouldConfirmPicker {
            onConfirm?(targetApplication)
        } else {
            onQuickPaste?(targetApplication)
        }
    }

    private func cancelTracking() {
        resetTracking(suppressVKeyUp: true)
        onCancel?()
    }

    private func resetTracking(suppressVKeyUp: Bool) {
        holdWorkItem?.cancel()
        holdWorkItem = nil
        repeatWorkItem?.cancel()
        repeatWorkItem = nil
        pollTimer?.invalidate()
        pollTimer = nil
        releasedSampleCount = 0
        isPollingReliable = false
        Key.navigation.forEach(unregister)
        isTrackingCommandShiftV = false
        isPickerVisible = false
        self.suppressNextVKeyUp = suppressVKeyUp
        targetApplication = nil
    }

    /// Safety net for a lost key-up, and for Command or Shift being released before V.
    private func startPollingIfNeeded() {
        pollTimer?.invalidate()
        pollTimer = nil
        releasedSampleCount = 0

        guard isPollingReliable else {
            return
        }

        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            self?.pollHeldKeys()
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func pollHeldKeys() {
        guard isTrackingCommandShiftV else {
            return
        }

        let flags = CGEventSource.flagsState(.combinedSessionState)
        let isHeld = CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_ANSI_V))
            && flags.contains(.maskCommand)
            && flags.contains(.maskShift)

        // Two samples in a row, so one stale reading cannot end the hold.
        releasedSampleCount = isHeld ? 0 : releasedSampleCount + 1
        if releasedSampleCount >= 2 {
            finishTracking(suppressVKeyUp: true)
        }
    }

    private func scheduleRepeatPaste(after delay: TimeInterval = 0.45) {
        guard repeatsWhileHeld else {
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.isTrackingCommandShiftV,
                  self.isPickerVisible,
                  self.repeatsWhileHeld else {
                return
            }

            self.onRepeatPaste?(self.targetApplication)
            self.scheduleRepeatPaste(after: 0.28)
        }

        repeatWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    // MARK: - Event tap (primary path)

    /// The tap swallows the arrow and Escape keys outright, so they never reach other apps and
    /// cannot clash with their Command-Shift-Arrow shortcuts. Hotkeys can't swallow, only compete,
    /// so they are registered only where the tap can't see keys (see below).
    private func startEventTap() {
        guard eventTap == nil else {
            return
        }

        let eventMask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { _, type, event, userInfo in
                guard let userInfo else {
                    return nil
                }

                let monitor = Unmanaged<HoldToPasteHotKeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                return monitor.handleTap(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        eventTapSource = source
    }

    private func stopEventTap() {
        if let eventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapSource, .commonModes)
            self.eventTapSource = nil
        }

        if let eventTap {
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }
    }

    private func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticEventMarker else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        if type == .keyDown, keyCode == CGKeyCode(kVK_ANSI_V), isEligibleCommandShiftV(event) {
            handlePastePressed()
            return nil
        }

        if type == .keyUp, keyCode == CGKeyCode(kVK_ANSI_V) {
            if isTrackingCommandShiftV {
                handlePasteReleased()
                return nil
            }

            if suppressNextVKeyUp {
                suppressNextVKeyUp = false
                return nil
            }
        }

        if type == .flagsChanged,
           isTrackingCommandShiftV,
           !isEligibleCommandShiftV(event) {
            finishTracking(suppressVKeyUp: true)
            return Unmanaged.passUnretained(event)
        }

        guard isPickerVisible else {
            return Unmanaged.passUnretained(event)
        }

        let key: Key
        switch keyCode {
        case CGKeyCode(kVK_UpArrow): key = .up
        case CGKeyCode(kVK_DownArrow): key = .down
        case CGKeyCode(kVK_LeftArrow): key = .left
        case CGKeyCode(kVK_RightArrow): key = .right
        case CGKeyCode(kVK_Escape): key = .escape
        default:
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            handle(key: key, isPressed: true)
        }
        return nil
    }

    private func isEligibleCommandShiftV(_ event: CGEvent) -> Bool {
        let flags = event.flags
        return flags.contains(.maskCommand)
            && flags.contains(.maskShift)
            && !flags.contains(.maskControl)
            && !flags.contains(.maskAlternate)
            && !flags.contains(.maskSecondaryFn)
    }

    /// Hotkey fallback for the keys, only when the tap can't do the job: Secure Event Input
    /// (a password field is focused) blinds it, and without Input Monitoring there is no tap.
    private func registerFallbackNavigationIfNeeded() {
        guard eventTap == nil || IsSecureEventInputEnabled() else {
            return
        }

        Key.navigation.forEach { _ = register($0) }
    }

    // MARK: - Carbon registration

    private func installEventHandler() -> Bool {
        guard eventHandlerRef == nil else {
            return true
        }

        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else {
                    return OSStatus(eventNotHandledErr)
                }

                var hotKeyID = EventHotKeyID()
                let parameterStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )

                guard parameterStatus == noErr,
                      hotKeyID.signature == HoldToPasteHotKeyMonitor.signature,
                      let key = Key(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }

                let monitor = Unmanaged<HoldToPasteHotKeyMonitor>.fromOpaque(userData).takeUnretainedValue()
                monitor.handle(key: key, isPressed: GetEventKind(event) == UInt32(kEventHotKeyPressed))
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )

        if status != noErr {
            NSLog("Unable to install hold-to-paste hotkey handler. OSStatus: %d", status)
            eventHandlerRef = nil
            return false
        }

        return true
    }

    private func removeEventHandler() {
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    @discardableResult
    private func register(_ key: Key) -> Bool {
        guard hotKeyRefs[key] == nil else {
            return true
        }

        var hotKeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            key.keyCode,
            UInt32(cmdKey) | UInt32(shiftKey),
            EventHotKeyID(signature: Self.signature, id: key.rawValue),
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        guard status == noErr, let hotKeyRef else {
            NSLog("Unable to register hold-to-paste hotkey %d. OSStatus: %d", key.rawValue, status)
            return false
        }

        hotKeyRefs[key] = hotKeyRef
        return true
    }

    private func unregister(_ key: Key) {
        if let hotKeyRef = hotKeyRefs.removeValue(forKey: key) {
            UnregisterEventHotKey(hotKeyRef)
        }
    }

    private func unregisterAll() {
        Key.allCases.forEach(unregister)
    }
}
