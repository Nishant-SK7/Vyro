import SwiftUI
import VyroDesignSystem
import VyroMediaLibrary
import VyroMPVCore
import VyroPersistence

/// Infuse-style Liquid Glass episode queue popover shown **only** when playing a TV series.
/// Highlights the currently playing episode with a checkmark, marks the upcoming episode as `NEXT`,
/// and lets users jump seamlessly between episodes with progress saved automatically.
struct SeriesQueuePopover: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var mpv: MPVEngine
    @EnvironmentObject private var glassSettings: GlassSettings

    let entry: LibraryEntry
    let seriesTitle: String
    let episodes: [GroupedEpisode]
    var maxHeight: CGFloat = 340
    let onSelectEpisode: (GroupedEpisode) -> Void
    let onOpenSeriesDetails: () -> Void

    private var statesByPath: [String: PlaybackStateRecord] {
        Dictionary(uniqueKeysWithValues: appState.recentStates.map { ($0.mediaPath, $0) })
    }

    private var currentIndex: Int? {
        episodes.firstIndex { $0.item.path == mpv.currentPath }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(episodes.enumerated()), id: \.element.id) { idx, ep in
                        let isCurrent = ep.item.path == mpv.currentPath
                        let isNext = currentIndex.map { idx == $0 + 1 } ?? false
                        let state = statesByPath[ep.item.path]

                        Button {
                            onSelectEpisode(ep)
                        } label: {
                            HStack(alignment: .center, spacing: 10) {
                                // Checkmark column (matches Infuse screenshot layout)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(isCurrent ? VyroTheme.accent : .clear)
                                    .frame(width: 16)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(ep.displayCode) - \(ep.displayTitle)")
                                        .font(.system(size: 13.5, weight: isCurrent ? .bold : .semibold))
                                        .foregroundStyle(isCurrent ? .white : .white.opacity(0.92))
                                        .lineLimit(1)

                                    HStack(spacing: 6) {
                                        Text(seriesTitle)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.white.opacity(0.55))
                                            .lineLimit(1)

                                        if let state, state.progress > 0.01 && !state.hasBeenWatched && !isCurrent {
                                            Text("• \(Int((state.progress * 100).rounded()))%")
                                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(VyroTheme.accent.opacity(0.9))
                                        } else if state?.hasBeenWatched == true && !isCurrent {
                                            Text("• Watched")
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.4))
                                        }
                                    }
                                }

                                Spacer(minLength: 8)

                                if isNext {
                                    Text("NEXT")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(VyroTheme.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(VyroTheme.accent.opacity(0.18)))
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isCurrent ? Color.white.opacity(0.10) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(QueueRowButtonStyle())
                    }
                }
                .padding(8)
                .background(PillScrollerAttachment(insets: NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 2)))
            }
            .frame(maxHeight: maxHeight)

            Divider().overlay(Color.white.opacity(0.12))

            Button(action: onOpenSeriesDetails) {
                HStack(spacing: 8) {
                    Text("View Series Details")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(QueueRowButtonStyle())
        }
        .frame(width: 310)
        .vyroGlass(glassSettings, cornerRadius: 18, tintOpacity: 0.58)
    }
}

private struct QueueRowButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.16 : (isHovered ? 0.08 : 0.0)))
            )
            .onHover { isHovered = $0 }
    }
}
