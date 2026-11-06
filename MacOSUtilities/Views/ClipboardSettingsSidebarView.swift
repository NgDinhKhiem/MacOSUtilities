import SwiftUI

/// Settings shown in their own floating window beside the clipboard popup.
struct ClipboardSettingsSidebarView: View {
    @ObservedObject var store: ClipboardHistoryStore
    @ObservedObject var panelState: ClipboardPanelState
    @ObservedObject var loginItemService: LoginItemService
    @ObservedObject var keepAwakeService: KeepAwakeService
    @ObservedObject var lidSleepOverrideService: LidSleepOverrideService
    @ObservedObject var holdToPasteService: HoldToPasteService
    @Binding var maxHistoryLength: Int
    @Binding var hotKeyPresetRawValue: String
    @Binding var keepAwakeEnabled: Bool
    @Binding var closedLidEnabled: Bool
    @Binding var holdToPasteEnabled: Bool
    @Binding var repeatPasteWhileHolding: Bool

    var body: some View {
        ZStack {
            AmbientGlassBackdrop()

            VStack(spacing: 10) {
                header

                ScrollView(.vertical) {
                    ClipboardSettingsView(
                        loginItemService: loginItemService,
                        keepAwakeService: keepAwakeService,
                        lidSleepOverrideService: lidSleepOverrideService,
                        holdToPasteService: holdToPasteService,
                        maxHistoryLength: $maxHistoryLength,
                        hotKeyPresetRawValue: $hotKeyPresetRawValue,
                        keepAwakeEnabled: $keepAwakeEnabled,
                        closedLidEnabled: $closedLidEnabled,
                        holdToPasteEnabled: $holdToPasteEnabled,
                        repeatPasteWhileHolding: $repeatPasteWhileHolding,
                        clearAll: store.clear,
                        isCompact: true
                    )
                    .padding(2)
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: .infinity)
            }
            .padding(10)
        }
        .frame(width: ClipboardPanelLayout.settingsSidebarWidth, height: ClipboardPanelLayout.mainSize.height)
        .floatingPanelChrome()
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "gearshape")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .glassIconTile(tint: .accentColor)

            Text("Settings")
                .font(.callout)
                .fontWeight(.semibold)

            Spacer()

            Button {
                panelState.isShowingSettings = false
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(GlassIconButtonStyle(tint: Color(nsColor: .secondaryLabelColor), size: 30))
            .help("Hide Settings")
        }
        .padding(12)
        .glassSurface(material: .thinMaterial, isInteractive: true)
    }
}
