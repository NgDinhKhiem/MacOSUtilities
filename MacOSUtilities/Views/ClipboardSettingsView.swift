import SwiftUI

struct ClipboardSettingsView: View {
    @ObservedObject var loginItemService: LoginItemService
    @ObservedObject var keepAwakeService: KeepAwakeService
    @ObservedObject var lidSleepOverrideService: LidSleepOverrideService
    @ObservedObject var holdToPasteService: HoldToPasteService
    @Binding var maxHistoryLength: Int
    @Binding var hotKeyPresetRawValue: String
    @Binding var keepAwakeEnabled: Bool
    /// Coupled in ClipboardRuntime: on turns Keep Mac Awake on; Keep Mac Awake off turns this off.
    @Binding var closedLidEnabled: Bool
    @Binding var holdToPasteEnabled: Bool
    @Binding var repeatPasteWhileHolding: Bool

    let clearAll: () -> Void
    let isCompact: Bool
    @ObservedObject var updateService: UpdateService = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 10 : 14) {
            if !isCompact {
                HStack(spacing: 10) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .glassIconTile()

                    Text("Clipboard History Settings")
                        .font(.headline)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                settingsRow("Maximum Items", systemImage: "number") {
                    historyLengthControl
                }

                VStack(alignment: .leading, spacing: 6) {
                    Label("Shortcut", systemImage: "keyboard")
                        .labelStyle(.titleAndIcon)

                    Picker("Shortcut", selection: $hotKeyPresetRawValue) {
                        ForEach(HotKeyPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset.rawValue)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                toggleRow("Open at Login", systemImage: "power", isOn: openAtLogin)

                toggleRow("Keep Mac Awake", systemImage: "cup.and.saucer.fill", isOn: $keepAwakeEnabled)

                toggleRow("Stay Awake with Lid Closed", systemImage: "laptopcomputer", isOn: $closedLidEnabled)
                    .padding(.leading, 18)

                if !lidSleepOverrideService.isActive {
                    statusText(
                        "Lid mode needs power connected. Asks for your admin password each time.",
                        color: .secondary
                    )
                }

                if let lidSleepStatus = lidSleepOverrideService.statusMessage {
                    statusText(lidSleepStatus, color: lidSleepOverrideService.isActive ? .secondary : .orange)
                }

                toggleRow("Hold Command-Shift-V to Paste", systemImage: "command", isOn: $holdToPasteEnabled)

                toggleRow("Repeat Paste While Holding", systemImage: "repeat", isOn: $repeatPasteWhileHolding)
                    .disabled(!holdToPasteEnabled)

                if let holdToPasteStatus = holdToPasteService.statusMessage {
                    statusText(holdToPasteStatus, color: .orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .glassSurface(cornerRadius: 10, material: .ultraThinMaterial)

            AuthenticatorSettingsView()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .glassSurface(cornerRadius: 10, material: .ultraThinMaterial)

            updatesSection
                .padding(10)
                .glassSurface(cornerRadius: 10, material: .ultraThinMaterial)

            if let statusText = loginItemStatusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(loginItemService.errorMessage == nil ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button(role: .destructive) {
                    clearAll()
                } label: {
                    Label("Clear All", systemImage: "trash")
                }
                .buttonStyle(GlassPillButtonStyle(tint: .red))

                Spacer()
            }
        }
        .padding(isCompact ? 0 : 14)
        .background {
            if !isCompact {
                AmbientGlassBackdrop()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isCompact ? 0 : GlassmorphismStyle.panelCornerRadius, style: .continuous))
        .onAppear {
            maxHistoryLength = ClipboardHistoryStore.clampedMaxHistoryLength(maxHistoryLength)
            loginItemService.refresh()
            lidSleepOverrideService.refreshCurrentSetting()
            if HotKeyPreset(rawValue: hotKeyPresetRawValue) == nil {
                hotKeyPresetRawValue = HotKeyPreset.commandShiftC.rawValue
            }
            updateService.checkIfStale()
        }
    }

    private var updatesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            settingsRow("Version \(updateService.currentVersion)", systemImage: "arrow.down.circle") {
                updateControl
            }

            updateStatus
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var updateControl: some View {
        switch updateService.state {
        case .idle, .upToDate, .failed:
            Button("Check for Updates") {
                updateService.checkForUpdates()
            }
            .buttonStyle(GlassPillButtonStyle(tint: .accentColor))
        case .checking, .installing:
            ProgressView()
                .controlSize(.small)
        case .available(let release), .installFailed(let release, _):
            if updateService.installBlocker == nil {
                Button(updateButtonTitle(for: release)) {
                    updateService.installUpdate()
                }
                .buttonStyle(GlassPillButtonStyle(tint: .accentColor, isProminent: true))
            } else {
                Button("View Release") {
                    updateService.openReleasePage()
                }
                .buttonStyle(GlassPillButtonStyle(tint: .accentColor, isProminent: true))
            }
        case .downloading(_, let progress):
            ProgressView(value: progress)
                .frame(width: 90)
        }
    }

    private func updateButtonTitle(for release: AppRelease) -> String {
        if case .installFailed = updateService.state { return "Retry Install" }
        return "Install \(release.version)"
    }

    @ViewBuilder
    private var updateStatus: some View {
        switch updateService.state {
        case .idle, .checking:
            EmptyView()
        case .upToDate:
            statusText("You're on the latest version.", color: .secondary)
        case .available(let release):
            VStack(alignment: .leading, spacing: 4) {
                statusText(
                    updateService.installBlocker ?? "Version \(release.version) is available. The app quits and relaunches to install.",
                    color: updateService.installBlocker == nil ? .secondary : .orange
                )

                Link("Release notes", destination: release.pageURL)
                    .font(.caption2)
            }
        case .downloading(let release, let progress):
            statusText("Downloading \(release.version)… \(Int(progress * 100))%", color: .secondary)
        case .installing(let release):
            statusText("Installing \(release.version). The app will relaunch.", color: .secondary)
        case .installFailed(_, let message), .failed(let message):
            statusText(message, color: .orange)
        }
    }

    private var clampedMaxHistoryLength: Binding<Int> {
        Binding {
            maxHistoryLength
        } set: { newValue in
            maxHistoryLength = ClipboardHistoryStore.clampedMaxHistoryLength(newValue)
        }
    }

    private var historyLengthControl: some View {
        HStack(spacing: 6) {
            Button {
                updateMaxHistoryLength(by: -1)
            } label: {
                Image(systemName: "minus")
            }
            .buttonStyle(GlassIconButtonStyle(tint: Color(nsColor: .secondaryLabelColor), size: 26))
            .disabled(maxHistoryLength <= ClipboardHistoryStore.maxHistoryLengthRange.lowerBound)
            .help("Decrease maximum items")

            TextField("Items", value: clampedMaxHistoryLength, format: .number)
                .multilineTextAlignment(.center)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .frame(width: 48)
                .glassInputField(tint: .accentColor)

            Button {
                updateMaxHistoryLength(by: 1)
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(GlassIconButtonStyle(tint: .accentColor, size: 26, isProminent: true))
            .disabled(maxHistoryLength >= ClipboardHistoryStore.maxHistoryLengthRange.upperBound)
            .help("Increase maximum items")
        }
    }

    private func settingsRow<Control: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 10) {
            Label(title, systemImage: systemImage)
                .labelStyle(.titleAndIcon)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            control()
                .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleRow(_ title: String, systemImage: String, isOn: Binding<Bool>) -> some View {
        settingsRow(title, systemImage: systemImage) {
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    private func statusText(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var openAtLogin: Binding<Bool> {
        Binding {
            loginItemService.isEnabled
        } set: { isEnabled in
            loginItemService.setEnabled(isEnabled)
        }
    }

    private func updateMaxHistoryLength(by delta: Int) {
        maxHistoryLength = ClipboardHistoryStore.clampedMaxHistoryLength(maxHistoryLength + delta)
    }

    private var loginItemStatusText: String? {
        loginItemService.errorMessage ?? loginItemService.statusMessage
    }
}
