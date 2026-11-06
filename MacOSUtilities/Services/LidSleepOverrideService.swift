import AppKit
import Foundation
import IOKit.ps

@MainActor
final class LidSleepOverrideService: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isSystemSleepDisabled: Bool?
    @Published private(set) var statusMessage: String?

    private var keepAliveProcess: Process?
    private var sentinelURL: URL?

    func enable() {
        guard !isActive else {
            return
        }

        // The previous watchdog restores sleep within ~2s of being turned off.
        guard keepAliveProcess == nil else {
            statusMessage = "Closed-lid mode is still turning off. Try again in a moment."
            return
        }

        guard isOnACPower else {
            statusMessage = "Connect power to enable closed-lid mode."
            return
        }

        guard confirmEnable() else {
            statusMessage = "Closed-lid mode was not enabled."
            return
        }

        guard let sentinelURL = makeSentinelFile(), startPowerWatchdog(sentinelURL: sentinelURL) else {
            statusMessage = "Administrator approval is required for closed-lid mode."
            return
        }

        self.sentinelURL = sentinelURL
        isActive = true
        statusMessage = "Closed-lid mode is active while on power."
        refreshCurrentSetting()
    }

    func disable() {
        guard let sentinelURL else {
            return
        }

        try? FileManager.default.removeItem(at: sentinelURL)
        self.sentinelURL = nil
        isActive = false
        statusMessage = nil
        refreshCurrentSetting()
    }

    func refreshCurrentSetting() {
        Task { [weak self] in
            let sleepDisabled = await Task.detached {
                Self.readCurrentSleepDisabledSetting()
            }.value

            guard let self else {
                return
            }

            self.isSystemSleepDisabled = sleepDisabled
            self.updateStatusForCurrentSystemSetting()
        }
    }

    private var isOnACPower: Bool {
        guard let source = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String? else {
            return false
        }

        return source == kIOPSACPowerValue
    }

    private func confirmEnable() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Enable Closed-Lid Mode?"
        alert.informativeText = "While Keep Mac Awake is on and power is connected, your Mac can remain running with its lid closed. Keep it on a hard, ventilated surface."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Enable")
        alert.addButton(withTitle: "Cancel")
        return SystemAlertPresenter.run(alert) == .alertFirstButtonReturn
    }

    private func makeSentinelFile() -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacOSUtilities-lid-awake-\(UUID().uuidString)")

        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            return nil
        }

        return url
    }

    private func startPowerWatchdog(sentinelURL: URL) -> Bool {
        let parentProcessID = ProcessInfo.processInfo.processIdentifier
        let command = """
        /bin/sh -c '/usr/bin/pmset -c disablesleep 1 || exit 1; trap "/usr/bin/pmset -c disablesleep 0" EXIT HUP INT TERM; while [ -f \(sentinelURL.path) ] && /bin/kill -0 \(parentProcessID) 2>/dev/null; do /bin/sleep 2; done'
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e",
            "do shell script \(appleScriptString(command)) with administrator privileges"
        ]

        do {
            try process.run()
            keepAliveProcess = process
            process.terminationHandler = { [weak self, weak process] _ in
                Task { @MainActor in
                    guard let self, self.keepAliveProcess === process else {
                        return
                    }

                    self.keepAliveProcess = nil
                    self.isActive = false
                    if self.sentinelURL != nil {
                        self.statusMessage = "Closed-lid mode could not stay enabled."
                        try? FileManager.default.removeItem(at: self.sentinelURL!)
                        self.sentinelURL = nil
                    }
                    self.refreshCurrentSetting()
                }
            }
            return true
        } catch {
            return false
        }
    }

    private func appleScriptString(_ value: String) -> String {
        let escapedValue = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escapedValue)\""
    }

    private func updateStatusForCurrentSystemSetting() {
        guard !isActive else {
            return
        }

        switch isSystemSleepDisabled {
        case true:
            statusMessage = "Closed-lid sleep prevention is enabled outside this app."
        case false:
            if statusMessage == "Closed-lid mode is active while on power." {
                statusMessage = nil
            }
        case nil:
            break
        }
    }

    nonisolated static func sleepDisabledSetting(from output: String) -> Bool? {
        let pattern = #"(?m)^\s*SleepDisabled\s+([01])\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                  in: output,
                  range: NSRange(output.startIndex..., in: output)
              ),
              let valueRange = Range(match.range(at: 1), in: output) else {
            return nil
        }

        return output[valueRange] == "1"
    }

    private nonisolated static func readCurrentSleepDisabledSetting() -> Bool? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "live"]
        process.standardOutput = output

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }

        guard process.terminationStatus == 0 else {
            return nil
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        let settingOutput = String(data: data, encoding: .utf8) ?? ""
        return sleepDisabledSetting(from: settingOutput)
    }
}
