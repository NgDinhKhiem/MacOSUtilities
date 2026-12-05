import SwiftUI

struct ClipboardPastePickerView: View {
    @ObservedObject var state: ClipboardPastePickerState
    @Namespace private var tabBubbleNamespace

    var body: some View {
        ZStack {
            AmbientGlassBackdrop()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .glassIconTile(tint: .accentColor)

                    Text("Paste")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))

                    Spacer()

                    HStack(spacing: 8) {
                        Text("\u{2190}\u{2192} Tabs")
                        Text("\u{2191}\u{2193} Select")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.thinMaterial, in: Capsule())
                    .accessibilityLabel("Left and right switch tabs. Up and down select an item.")
                }
                Text(state.selectedTab == .authCodes
                     ? "Release V to paste the current code"
                     : "Release V to paste the selected item")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                .padding(12)
                .glassSurface(material: .thinMaterial, isInteractive: true)

                tabSwitcher

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            // Identity must be the candidate, not its index: index identity lets
                            // lazy rows carry stale highlight state across tabs and sessions.
                            ForEach(state.visibleCandidates) { candidate in
                                ClipboardPastePickerRow(
                                    candidate: candidate,
                                    isSelected: state.selectedCandidateID == candidate.id
                                )
                            }
                        }
                        .padding(8)
                    }
                    // Fresh scroll view per tab and per show; nothing is recycled from before.
                    .id("\(state.sessionID.uuidString)-\(state.selectedTab.title)")
                    .glassSurface(material: .ultraThinMaterial)
                    .onChange(of: state.selectedCandidateID) { _, selectedID in
                        guard let selectedID else {
                            return
                        }

                        // Instant, minimal scroll: animating it while keys repeat left rows
                        // mid-transition when the lazy stack recycled them.
                        proxy.scrollTo(selectedID)
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 520, height: 350)
        .clipShape(RoundedRectangle(cornerRadius: GlassmorphismStyle.panelCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: GlassmorphismStyle.panelCornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9)
        }
        .shadow(color: .black.opacity(0.30), radius: 28, x: 0, y: 14)
    }

    private var tabSwitcher: some View {
        HStack(spacing: 0) {
            ForEach(ClipboardPastePickerSource.allCases) { tab in
                let isSelected = state.selectedTab == tab

                Button {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                        state.select(tab: tab)
                    }
                } label: {
                    ZStack {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(.thinMaterial)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(tab.tint.opacity(0.42))
                                }
                                .matchedGeometryEffect(id: "paste-picker-tab", in: tabBubbleNamespace)
                        }

                        HStack(spacing: 5) {
                            if tab == .authCodes {
                                Image(systemName: "key.fill")
                                    .accessibilityHidden(true)
                            }
                            Text(tab.title)
                        }
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.74))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(state.candidates(for: tab).isEmpty)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.80), value: state.selectedTab)
    }
}

private struct ClipboardPastePickerRow: View {
    let candidate: ClipboardPastePickerCandidate
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            previewIcon

            Text(candidate.title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if candidate.isHidden {
                Label("Hidden", systemImage: "eye.slash.fill")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .textCase(.uppercase)
                    .foregroundStyle(isSelected ? Color.white : Color.purple)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.purple.opacity(isSelected ? 0.45 : 0.18)))
                    .overlay(Capsule().strokeBorder(Color.purple.opacity(0.45), lineWidth: 0.6))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? candidate.source.tint.opacity(0.42) : Color.clear)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.34), lineWidth: 0.8)
                    }
                }
        }
        .shadow(color: isSelected ? candidate.source.tint.opacity(0.24) : .clear, radius: 8, x: 0, y: 3)
        // No implicit highlight animation: the selected row must be exact on every frame.
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private var previewIcon: some View {
        if candidate.isHidden {
            Image(systemName: "lock.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(
                    LinearGradient(
                        colors: [Color.purple.opacity(0.55), Color.indigo.opacity(0.35)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
        } else if let image = candidate.thumbnailImage {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            Image(systemName: candidate.authAccountID == nil ? candidate.preview.systemImage : "key.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(candidate.source.tint)
                .frame(width: 32, height: 32)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}
