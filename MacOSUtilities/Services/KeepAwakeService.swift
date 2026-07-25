import Foundation
import IOKit.pwr_mgt

protocol KeepAwakeAssertionManaging {
    func createAssertion(type: CFString, name: CFString, identifier: inout IOPMAssertionID) -> IOReturn
    func releaseAssertion(_ identifier: IOPMAssertionID) -> IOReturn
}

private struct SystemKeepAwakeAssertionManager: KeepAwakeAssertionManaging {
    func createAssertion(type: CFString, name: CFString, identifier: inout IOPMAssertionID) -> IOReturn {
        IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), name, &identifier)
    }

    func releaseAssertion(_ identifier: IOPMAssertionID) -> IOReturn {
        IOPMAssertionRelease(identifier)
    }
}

protocol PowerModeProviding {
    var isLowPowerModeEnabled: Bool { get }
}

private struct SystemPowerModeProvider: PowerModeProviding {
    var isLowPowerModeEnabled: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}

@MainActor
final class KeepAwakeService: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isLowPowerModeEnabled: Bool

    var onLowPowerModeEnabled: (() -> Void)?

    private let assertionManager: any KeepAwakeAssertionManaging
    private let powerModeProvider: any PowerModeProviding
    private var systemSleepAssertionID: IOPMAssertionID?
    private var displaySleepAssertionID: IOPMAssertionID?
    private var powerStateObserver: NSObjectProtocol?

    init(
        assertionManager: any KeepAwakeAssertionManaging = SystemKeepAwakeAssertionManager(),
        powerModeProvider: any PowerModeProviding = SystemPowerModeProvider(),
        observesPowerStateChanges: Bool = true
    ) {
        self.assertionManager = assertionManager
        self.powerModeProvider = powerModeProvider
        self.isLowPowerModeEnabled = powerModeProvider.isLowPowerModeEnabled

        guard observesPowerStateChanges else {
            return
        }

        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handlePowerStateChange()
            }
        }
    }

    deinit {
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
        }

    }

    @discardableResult
    func start() -> Bool {
        refreshPowerMode()
        guard !isLowPowerModeEnabled else {
            return false
        }

        guard !isActive else {
            return true
        }

        var systemAssertionID = IOPMAssertionID(0)
        let systemResult = assertionManager.createAssertion(
            type: kIOPMAssertPreventUserIdleSystemSleep as CFString,
            name: "MacOSUtilities Keep Mac Awake" as CFString,
            identifier: &systemAssertionID
        )
        guard systemResult == kIOReturnSuccess else {
            return false
        }

        var displayAssertionID = IOPMAssertionID(0)
        let displayResult = assertionManager.createAssertion(
            type: kIOPMAssertPreventUserIdleDisplaySleep as CFString,
            name: "MacOSUtilities Keep Mac Awake" as CFString,
            identifier: &displayAssertionID
        )
        guard displayResult == kIOReturnSuccess else {
            _ = assertionManager.releaseAssertion(systemAssertionID)
            return false
        }

        systemSleepAssertionID = systemAssertionID
        displaySleepAssertionID = displayAssertionID
        isActive = true
        return true
    }

    func stop() {
        releaseAssertions()
        isActive = false
    }

    func handlePowerStateChange() {
        refreshPowerMode()
        guard isLowPowerModeEnabled, isActive else {
            return
        }

        stop()
        onLowPowerModeEnabled?()
    }

    private func refreshPowerMode() {
        isLowPowerModeEnabled = powerModeProvider.isLowPowerModeEnabled
    }

    private func releaseAssertions() {
        if let displaySleepAssertionID {
            _ = assertionManager.releaseAssertion(displaySleepAssertionID)
            self.displaySleepAssertionID = nil
        }

        if let systemSleepAssertionID {
            _ = assertionManager.releaseAssertion(systemSleepAssertionID)
            self.systemSleepAssertionID = nil
        }
    }
}
