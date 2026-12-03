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

/// Keeps the Mac awake with power assertions. They work on battery and in Low Power Mode,
/// so neither blocks it.
@MainActor
final class KeepAwakeService: ObservableObject {
    @Published private(set) var isActive = false
    private let assertionManager: any KeepAwakeAssertionManaging
    private var systemSleepAssertionID: IOPMAssertionID?
    private var displaySleepAssertionID: IOPMAssertionID?

    init(assertionManager: any KeepAwakeAssertionManaging = SystemKeepAwakeAssertionManager()) {
        self.assertionManager = assertionManager
    }

    @discardableResult
    func start() -> Bool {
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
