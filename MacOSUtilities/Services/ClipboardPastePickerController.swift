import AppKit
import SwiftUI

enum ClipboardPastePickerSource: CaseIterable, Hashable, Identifiable {
    case recent
    case saved

    var title: String {
        switch self {
        case .recent:
            return "Recent"
        case .saved:
            return "Saved"
        }
    }

    var id: Self { self }

    var tint: Color {
        switch self {
        case .recent:
            return .accentColor
        case .saved:
            return .orange
        }
    }
}

struct ClipboardPastePickerCandidate: Identifiable {
    let id: String
    let source: ClipboardPastePickerSource
    let title: String
    let preview: ClipboardPreview
    let thumbnailImage: NSImage?
    let items: [ClipboardStoredItem]
    let isHidden: Bool

    init(entry: ClipboardHistoryEntry) {
        id = "recent-\(entry.id.uuidString)"
        source = .recent
        title = entry.preview.title
        preview = entry.preview
        thumbnailImage = entry.thumbnailImage
        items = entry.items
        isHidden = false
    }

    init(entry: LongTermClipboardEntry) {
        id = "saved-\(entry.id.uuidString)"
        source = .saved
        title = entry.displayTitle
        preview = entry.entry.preview
        // Never decode or show the image of a hidden value.
        thumbnailImage = entry.isHidden ? nil : entry.entry.thumbnailImage
        items = entry.entry.items
        isHidden = entry.isHidden
    }
}

@MainActor
final class ClipboardPastePickerState: ObservableObject {
    @Published private(set) var recentCandidates: [ClipboardPastePickerCandidate] = []
    @Published private(set) var savedCandidates: [ClipboardPastePickerCandidate] = []
    @Published private(set) var selectedTab: ClipboardPastePickerSource = .recent
    @Published private(set) var selectedCandidateID: ClipboardPastePickerCandidate.ID?
    /// Changes on every show so the list is rebuilt fresh: no recycled rows or stale scroll offset.
    @Published private(set) var sessionID = UUID()

    var candidates: [ClipboardPastePickerCandidate] {
        recentCandidates + savedCandidates
    }

    var visibleCandidates: [ClipboardPastePickerCandidate] {
        switch selectedTab {
        case .recent:
            return recentCandidates
        case .saved:
            return savedCandidates
        }
    }

    var selectedCandidate: ClipboardPastePickerCandidate? {
        visibleCandidates.first { $0.id == selectedCandidateID }
    }

    func show(recent: [ClipboardHistoryEntry], saved: [LongTermClipboardEntry]) {
        sessionID = UUID()
        recentCandidates = recent.map(ClipboardPastePickerCandidate.init(entry:))
        savedCandidates = saved.map(ClipboardPastePickerCandidate.init(entry:))
        selectedTab = recentCandidates.isEmpty ? .saved : .recent
        selectedCandidateID = visibleCandidates.first?.id
    }

    func hide() {
        recentCandidates = []
        savedCandidates = []
        selectedTab = .recent
        selectedCandidateID = nil
    }

    func moveSelection(by direction: Int) {
        guard !visibleCandidates.isEmpty else {
            return
        }

        let currentIndex = visibleCandidates.firstIndex { $0.id == selectedCandidateID } ?? 0
        let targetIndex = min(max(currentIndex + direction, 0), visibleCandidates.count - 1)
        selectedCandidateID = visibleCandidates[targetIndex].id
    }

    func moveTab(by direction: Int) {
        guard direction != 0 else {
            return
        }

        let targetTab: ClipboardPastePickerSource = selectedTab == .recent ? .saved : .recent
        guard !candidates(for: targetTab).isEmpty else {
            return
        }

        selectedTab = targetTab
        selectedCandidateID = visibleCandidates.first?.id
    }

    func select(tab: ClipboardPastePickerSource) {
        guard !candidates(for: tab).isEmpty else {
            return
        }

        selectedTab = tab
        selectedCandidateID = visibleCandidates.first?.id
    }

    private func candidates(for tab: ClipboardPastePickerSource) -> [ClipboardPastePickerCandidate] {
        switch tab {
        case .recent:
            return recentCandidates
        case .saved:
            return savedCandidates
        }
    }
}

private final class ClipboardPastePickerWindow: NSPanel {
    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }
}

@MainActor
final class ClipboardPastePickerController {
    private weak var store: ClipboardHistoryStore?
    private weak var longTermStore: LongTermClipboardStore?
    private let state = ClipboardPastePickerState()
    private var panel: ClipboardPastePickerWindow?
    private var hostingController: NSHostingController<ClipboardPastePickerView>?

    func configure(store: ClipboardHistoryStore, longTermStore: LongTermClipboardStore) {
        self.store = store
        self.longTermStore = longTermStore
    }

    func show() {
        guard let store, let longTermStore else {
            return
        }

        state.show(recent: store.entries, saved: longTermStore.entries)
        guard !state.candidates.isEmpty else {
            return
        }

        let panel = panel ?? makePanel()
        if let hostingController {
            hostingController.rootView = ClipboardPastePickerView(state: state)
        } else {
            let hostingController = NSHostingController(rootView: ClipboardPastePickerView(state: state))
            panel.contentViewController = hostingController
            self.hostingController = hostingController
        }

        let screen = activeScreen()
        let frame = centeredFrame(on: screen)
        panel.setFrame(frame, display: false)

        // Render the new state before showing, so the previous session's frame never flashes.
        hostingController?.view.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        state.hide()
    }

    func moveSelection(by direction: Int) {
        state.moveSelection(by: direction)
    }

    func moveTab(by direction: Int) {
        state.moveTab(by: direction)
    }

    var selectedItems: [ClipboardStoredItem]? {
        state.selectedCandidate?.items
    }

    private func makePanel() -> ClipboardPastePickerWindow {
        let panel = ClipboardPastePickerWindow(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.isReleasedWhenClosed = false
        panel.level = .popUpMenu
        panel.worksWhenModal = true
        self.panel = panel
        return panel
    }

    private func activeScreen() -> NSScreen {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return screen
        }

        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            fatalError("No screen is available for the paste picker.")
        }

        return screen
    }

    private func centeredFrame(on screen: NSScreen) -> NSRect {
        let size = NSSize(width: 520, height: 350)
        let frame = screen.visibleFrame
        return NSRect(
            x: frame.midX - size.width / 2,
            y: frame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }
}
