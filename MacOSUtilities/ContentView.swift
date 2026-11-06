//
//  ContentView.swift
//  MacOSUtilities

import SwiftUI

struct ContentView: View {
    @ObservedObject var store: ClipboardHistoryStore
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

    let showPanel: () -> Void
    let showScreenshotOverlay: () -> Void

    @State private var isShowingSettings = false

    var body: some View {
        NavigationSplitView {
            ClipboardHistoryListView(
                store: store,
                activationMode: .selectOnly
            )
            .navigationTitle("Clipboard")
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
            .toolbar {
                ToolbarItem {
                    Button(action: showScreenshotOverlay) {
                        Image(systemName: "camera.viewfinder")
                    }
                    .buttonStyle(GlassIconButtonStyle(tint: .orange, size: 30, isProminent: true))
                    .accessibilityLabel("Capture Screenshot")
                    .help("Capture Screenshot")
                }

                ToolbarItem {
                    Button(action: showPanel) {
                        Image(systemName: "rectangle.on.rectangle")
                    }
                    .buttonStyle(GlassIconButtonStyle(tint: .accentColor, size: 30, isProminent: true))
                    .accessibilityLabel("Show Clipboard History")
                    .help("Show Clipboard History")
                }

                ToolbarItem {
                    Button {
                        isShowingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .buttonStyle(GlassIconButtonStyle(tint: Color(nsColor: .secondaryLabelColor), size: 30))
                    .accessibilityLabel("Clipboard History Settings")
                    .help("Clipboard History Settings")
                }
            }
        } detail: {
            ClipboardDetailView(
                entry: store.selectedEntry,
                restore: { entry in
                    _ = store.restoreToSystemClipboard(entry)
                },
                clearAll: store.clear
            )
        }
        .sheet(isPresented: $isShowingSettings) {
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
                isCompact: false
            )
            .padding()
            .frame(width: 420)
        }
        .onAppear {
            if store.selectedEntryID == nil {
                store.selectFirst()
            }
        }
    }
}

#Preview {
    ContentView(
        store: ClipboardHistoryStore.previewStore,
        loginItemService: LoginItemService(),
        keepAwakeService: KeepAwakeService(),
        lidSleepOverrideService: LidSleepOverrideService(),
        holdToPasteService: HoldToPasteService(),
        maxHistoryLength: .constant(30),
        hotKeyPresetRawValue: .constant(HotKeyPreset.commandShiftC.rawValue),
        keepAwakeEnabled: .constant(false),
        closedLidEnabled: .constant(false),
        holdToPasteEnabled: .constant(false),
        repeatPasteWhileHolding: .constant(false),
        showPanel: {},
        showScreenshotOverlay: {}
    )
}
