import AppKit
import VyroDesignSystem
import VyroMediaLibrary
import SwiftUI

struct MediaCardView: View {
    @EnvironmentObject private var appState: AppState
    let item: MediaItem
    let progress: Double
    let isWatched: Bool
    let cardWidth: CGFloat?

    @State private var thumbnail: NSImage?
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        if let thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Rectangle()
                                .fill(VyroTheme.surfaceElevated)
                                .overlay(
                                    Image(systemName: "film")
                                        .font(.system(size: 26))
                                        .foregroundStyle(VyroTheme.textTertiary)
                                )
                        }
                    }
                    .clipped()

                // Hover play indicator
                if isHovered {
                    Color.black.opacity(0.28)
                        .overlay(
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.white.opacity(0.92))
                                .shadow(radius: 8)
                        )
                }

                // Bottom orange progress bar matching the reference screenshot
                if progress > 0.01 && !isWatched {
                    GeometryReader { geo in
                        VStack {
                            Spacer()
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.22)).frame(height: 3.5)
                                Rectangle().fill(VyroTheme.accent).frame(width: geo.size.width * min(max(progress, 0), 1), height: 3.5)
                            }
                        }
                    }
                }

                if isWatched {
                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(VyroTheme.accent)
                                .background(Circle().fill(Color.black.opacity(0.6)))
                                .padding(8)
                        }
                        Spacer()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(isHovered ? 0.25 : 0.08), lineWidth: 1)
            )
            .scaleEffect(isHovered ? 1.02 : 1.0)
            .animation(appState.glassSettings.animation(VyroTheme.snappySpring), value: isHovered)

            Text(item.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Text(item.year ?? item.category.rawValue)
                .font(.system(size: 11.5))
                .foregroundStyle(VyroTheme.textTertiary)
                .lineLimit(1)
        }
        .frame(width: cardWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            appState.openMediaItem(item, queue: appState.libraryService.items)
        }
        .contextMenu {
            Button("Play") {
                appState.openMediaItem(item, queue: appState.libraryService.items)
            }
            Button(isWatched ? "Mark as Unwatched" : "Mark as Watched") {
                appState.toggleWatched(path: item.path, title: item.title, watched: !isWatched)
            }
            Button("Remove from Recents") {
                appState.removeFromRecents(path: item.path)
            }
            Divider()
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
        .task(id: item.path) {
            thumbnail = await ThumbnailService.shared.thumbnail(for: item.url)
        }
    }
}
