import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

@MainActor
final class HoldToPasteService: ObservableObject {
    @Published private(set) var statusMessage: String?

    private let eventTap = HoldToPasteEventTap()
    private var presentPicker: (() -> Void)?
    private var dismissPicker: (() -> Void)?
    private var moveSelection: ((Int) -> Void)?
    private var moveTab: ((Int) -> Void)?
    private var selectedItems: (() -> [ClipboardStoredItem]?)?
    private var didRequestAccessibilityPermission = false
    private var didRequestInputMonitoringPermission = false
    private var pendingRepeatPasteWorkItem: DispatchWorkItem?

    init() {
        eventTap.onPickerRequested = { [weak self] in
            Task { @MainActor in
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
                self?.pasteSelectedItem(into: targetApplication, dismissingPicker: true)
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
        eventTap.onShortcutReleased = { [weak self] in
            Task { @MainActor in
                self?.cancelPendingRepeatPaste()
            }
        }
    }

    func configure(
        presentPicker: @escaping () -> Void,
        dismissPicker: @escaping () -> Void,
        moveSelection: @escaping (Int) -> Void,
        moveTab: @escaping (Int) -> Void,
        selectedItems: @escaping () -> [ClipboardStoredItem]?
    ) {
        self.presentPicker = presentPicker
        self.dismissPicker = dismissPicker
        self.moveSelection = moveSelection
        self.moveTab = moveTab
        self.selectedItems = selectedItems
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

        guard ensureInputMonitoringPermission() else {
            statusMessage = "Allow Input Monitoring to detect Command-Shift-V."
            return false
        }

        guard eventTap.start() else {
            statusMessage = "Command-Shift-V picker shortcut could not start."
            return false
        }

        statusMessage = nil
        return true
    }

    func stop() {
        eventTap.stop()
        cancelPendingRepeatPaste()
        dismissPicker?()
        statusMessage = nil
    }

    private func pasteSelectedItem(
        into targetApplication: NSRunningApplication?,
        dismissingPicker: Bool
    ) {
        guard let items = selectedItems?(), !items.isEmpty else {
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

        sendCommandV(to: targetApplication, cancelsWhenShortcutEnds: !dismissingPicker)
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

    private func ensureInputMonitoringPermission() -> Bool {
        guard CGPreflightListenEventAccess() else {
            if !didRequestInputMonitoringPermission {
                didRequestInputMonitoringPermission = true
                CGRequestListenEventAccess()
            }
            return false
        }

        return true
    }

    private func sendCommandV(
        to targetApplication: NSRunningApplication?,
        cancelsWhenShortcutEnds: Bool = false
    ) {
        if targetApplication?.isActive == false {
            targetApplication?.activate(options: [.activateAllWindows])
        }

        // Give the pasteboard server and foreground app time to settle before typing.
        let workItem = DispatchWorkItem {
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
                    value: HoldToPasteEventTap.syntheticEventMarker
                )
                event?.post(tap: .cghidEventTap)
            }
        }

        if cancelsWhenShortcutEnds {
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

private final class HoldToPasteEventTap {
    static let syntheticEventMarker: Int64 = 1_297_036_624

    var onPickerRequested: (() -> Void)?
    var onMoveSelection: ((Int) -> Void)?
    var onMoveTab: ((Int) -> Void)?
    var onConfirm: ((NSRunningApplication?) -> Void)?
    var onRepeatPaste: ((NSRunningApplication?) -> Void)?
    var onCancel: (() -> Void)?
    var onShortcutReleased: (() -> Void)?

    private(set) var isRunning = false
    var repeatsWhileHeld = false
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var repeatWorkItem: DispatchWorkItem?
    private var isShortcutPressed = false
    private var isPickerVisible = false
    private var suppressNextVKeyUp = false
    private var targetApplication: NSRunningApplication?

    func start() -> Bool {
        guard !isRunning else {
            return true
        }

        let eventMask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)

        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { _, type, event, userInfo in
                guard let userInfo else {
                    return nil
                }

                let observer = Unmanaged<HoldToPasteEventTap>
                    .fromOpaque(userInfo)
                    .takeUnretainedValue()
                return observer.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)

        self.eventTap = eventTap
        runLoopSource = source
        isRunning = true
        return true
    }

    func stop() {
        resetPicker(suppressVKeyUp: false)

        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }

        if let eventTap {
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
        }

        isRunning = false
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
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
            openPicker()
            return nil
        }

        if type == .keyUp, keyCode == CGKeyCode(kVK_ANSI_V) {
            if isShortcutPressed {
                releaseShortcut()
                return nil
            }

            if suppressNextVKeyUp {
                suppressNextVKeyUp = false
                return nil
            }
        }

        if type == .flagsChanged,
           isShortcutPressed,
           !isEligibleCommandShiftV(event) {
            releaseShortcut(suppressVKeyUp: true)
            return Unmanaged.passUnretained(event)
        }

        guard isPickerVisible else {
            return Unmanaged.passUnretained(event)
        }

        switch keyCode {
        case CGKeyCode(kVK_UpArrow):
            if type == .keyDown {
                onMoveSelection?(-1)
            }
            return nil
        case CGKeyCode(kVK_DownArrow):
            if type == .keyDown {
                onMoveSelection?(1)
            }
            return nil
        case CGKeyCode(kVK_LeftArrow):
            if type == .keyDown {
                onMoveTab?(-1)
            }
            return nil
        case CGKeyCode(kVK_RightArrow):
            if type == .keyDown {
                onMoveTab?(1)
            }
            return nil
        case CGKeyCode(kVK_Return), CGKeyCode(kVK_ANSI_KeypadEnter):
            if type == .keyDown {
                confirmPicker()
            }
            return nil
        case CGKeyCode(kVK_Escape):
            if type == .keyDown {
                cancelPicker()
            }
            return nil
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func isEligibleCommandShiftV(_ event: CGEvent) -> Bool {
        let flags = event.flags
        return flags.contains(.maskCommand)
            && flags.contains(.maskShift)
            && !flags.contains(.maskControl)
            && !flags.contains(.maskAlternate)
            && !flags.contains(.maskSecondaryFn)
    }

    private func openPicker() {
        guard !isShortcutPressed else {
            return
        }

        isShortcutPressed = true
        if !isPickerVisible {
            isPickerVisible = true
            targetApplication = NSWorkspace.shared.frontmostApplication
            onPickerRequested?()
        }
        scheduleRepeatPaste()
    }

    private func releaseShortcut(suppressVKeyUp: Bool = false) {
        repeatWorkItem?.cancel()
        repeatWorkItem = nil
        isShortcutPressed = false
        self.suppressNextVKeyUp = suppressVKeyUp
        onShortcutReleased?()
    }

    private func confirmPicker() {
        let targetApplication = targetApplication
        resetPicker(suppressVKeyUp: false)
        onConfirm?(targetApplication)
    }

    private func cancelPicker() {
        resetPicker(suppressVKeyUp: false)
        onCancel?()
    }

    private func resetPicker(suppressVKeyUp: Bool) {
        repeatWorkItem?.cancel()
        repeatWorkItem = nil
        isShortcutPressed = false
        isPickerVisible = false
        self.suppressNextVKeyUp = suppressVKeyUp
        targetApplication = nil
    }

    private func scheduleRepeatPaste(after delay: TimeInterval = 0.45) {
        guard repeatsWhileHeld else {
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.isShortcutPressed,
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
}
