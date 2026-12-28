import AppKit
import SwiftUI
import VyroDesignSystem
import VyroMediaLibrary
import VyroPersistence

/// Standard raw-file card (used in FilesBrowserView).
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

                if isHovered {
                    Color.black.opacity(0.28)
                        .overlay(
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 40))
                                .foregroundStyle(.white.opacity(0.92))
                                .shadow(radius: 8)
                        )
                }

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

/// Wide 16:9 Infuse-style card for Home "Continue Watching / Up Next" shelf.
/// Prefers cached backdrop artwork from disk (works 100% offline once fetched), falls back to local video thumbnail.
struct EntryBannerCardView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var metadataService: MetadataService

    let entry: LibraryEntry
    let statesByPath: [String: PlaybackStateRecord]
    let cardWidth: CGFloat

    @State private var localThumb: NSImage?
    @State private var isHovered = false

    private var upNext: GroupedEpisode? {
        entry.upNextEpisode(statesByPath: statesByPath)
    }

    private var targetItem: MediaItem {
        upNext?.item ?? entry.primaryItem
    }

    private var state: PlaybackStateRecord? {
        statesByPath[targetItem.path]
    }

    private var subtitleLine: String {
        if let ep = upNext {
            return "\(ep.displayCode) - \(ep.displayTitle)"
        }
        return entry.subtitleText
    }

    private var artwork: NSImage? {
        if let meta = entry.metadata, meta.status == .matched {
            if let bp = meta.backdropLocalPath, let img = NSImage(contentsOfFile: bp) {
                return img
            }
            if let sp = upNext?.episodeMetadata?.stillLocalPath, let img = NSImage(contentsOfFile: sp) {
                return img
            }
            if let pp = meta.posterLocalPath, let img = NSImage(contentsOfFile: pp) {
                return img
            }
        }
        return localThumb
    }

    var body: some View {
        let progress = state?.progress ?? 0
        let isWatched = state?.hasBeenWatched == true

        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .frame(width: cardWidth, height: cardWidth * 9.0 / 16.0)
                    .overlay {
                        if let artwork {
                            Image(nsImage: artwork)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Rectangle()
                                .fill(VyroTheme.surfaceElevated)
                                .overlay(
                                    Image(systemName: entry.isTVSeries ? "tv" : "film")
                                        .font(.system(size: 28))
                                        .foregroundStyle(VyroTheme.textTertiary)
                                )
                        }
                    }
                    .clipped()

                if isHovered {
                    Color.black.opacity(0.28)
                        .overlay(
                            Button {
                                appState.openMediaItem(targetItem, queue: entry.orderedMediaItems)
                            } label: {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 42))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .shadow(radius: 10)
                            }
                            .buttonStyle(.plain)
                        )
                }

                if progress > 0.01 && !isWatched {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.24)).frame(height: 3.5)
                        Rectangle().fill(VyroTheme.accent).frame(width: cardWidth * min(max(progress, 0), 1), height: 3.5)
                    }
                }
            }
            .frame(width: cardWidth, height: cardWidth * 9.0 / 16.0)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(isHovered ? 0.28 : 0.08), lineWidth: 1)
            )
            .scaleEffect(isHovered ? 1.02 : 1.0)
            .animation(appState.glassSettings.animation(VyroTheme.snappySpring), value: isHovered)

            Text(entry.displayTitle)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Text(subtitleLine)
                .font(.system(size: 11.5))
                .foregroundStyle(VyroTheme.textTertiary)
                .lineLimit(1)
        }
        .frame(width: cardWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            appState.openDetail(entry)
        }
        .contextMenu {
            Button("View Details") { appState.openDetail(entry) }
            Button("Play") { appState.openMediaItem(targetItem, queue: entry.orderedMediaItems) }
            Button("Refresh Metadata") { metadataService.refreshItem(targetItem) }
            Divider()
            Button(isWatched ? "Mark as Unwatched" : "Mark as Watched") {
                appState.toggleWatched(path: targetItem.path, title: targetItem.title, watched: !isWatched)
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([targetItem.url])
            }
        }
        .task(id: targetItem.path) {
            if entry.metadata?.backdropLocalPath == nil && entry.metadata?.posterLocalPath == nil {
                localThumb = await ThumbnailService.shared.thumbnail(for: targetItem.url)
            }
        }
    }
}

/// Vertical 2:3 Infuse-style Poster card for "Picks / Recently Added / Library" shelves.
/// Automatically groups all episodes of a TV show into a single poster card.
struct EntryPosterCardView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var metadataService: MetadataService

    let entry: LibraryEntry
    let statesByPath: [String: PlaybackStateRecord]
    var cardWidth: CGFloat? = 152

    @State private var localThumb: NSImage?
    @State private var isHovered = false

    private var upNext: GroupedEpisode? {
        entry.upNextEpisode(statesByPath: statesByPath)
    }

    private var targetItem: MediaItem {
        upNext?.item ?? entry.primaryItem
    }

    private var progress: Double {
        statesByPath[targetItem.path]?.progress ?? 0
    }

    private var isWatched: Bool {
        if case .series(_, _, _, let episodes) = entry {
            return episodes.allSatisfy { statesByPath[$0.item.path]?.hasBeenWatched == true }
        }
        return statesByPath[targetItem.path]?.hasBeenWatched == true
    }

    private var posterImage: NSImage? {
        if let pp = entry.metadata?.posterLocalPath, let img = NSImage(contentsOfFile: pp) {
            return img
        }
        if let bp = entry.metadata?.backdropLocalPath, let img = NSImage(contentsOfFile: bp) {
            return img
        }
        return localThumb
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        if let posterImage {
                            Image(nsImage: posterImage)
                                .resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Rectangle()
                                .fill(VyroTheme.surfaceElevated)
                                .overlay(
                                    VStack(spacing: 8) {
                                        Image(systemName: entry.isTVSeries ? "tv" : "film")
                                            .font(.system(size: 28))
                                            .foregroundStyle(VyroTheme.textTertiary)
                                        Text(entry.displayTitle)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.6))
                                            .multilineTextAlignment(.center)
                                            .lineLimit(3)
                                            .padding(.horizontal, 10)
                                    }
                                )
                        }
                    }
                    .clipped()

                if isHovered {
                    Color.black.opacity(0.28)
                        .overlay(
                            Button {
                                appState.openMediaItem(targetItem, queue: entry.orderedMediaItems)
                            } label: {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 38))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .shadow(radius: 8)
                            }
                            .buttonStyle(.plain)
                        )
                }

                if progress > 0.01 && !isWatched {
                    GeometryReader { geo in
                        VStack {
                            Spacer()
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.24)).frame(height: 3.5)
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
                                .font(.system(size: 15))
                                .foregroundStyle(VyroTheme.accent)
                                .background(Circle().fill(Color.black.opacity(0.6)))
                                .padding(7)
                        }
                        Spacer()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(isHovered ? 0.28 : 0.08), lineWidth: 1)
            )
            .scaleEffect(isHovered ? 1.025 : 1.0)
            .animation(appState.glassSettings.animation(VyroTheme.snappySpring), value: isHovered)

            Text(entry.displayTitle)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Text(entry.subtitleText)
                .font(.system(size: 11))
                .foregroundStyle(VyroTheme.textTertiary)
                .lineLimit(1)
        }
        .frame(width: cardWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            appState.openDetail(entry)
        }
        .contextMenu {
            Button("View Details") { appState.openDetail(entry) }
            Button("Play") { appState.openMediaItem(targetItem, queue: entry.orderedMediaItems) }
            Button("Refresh Metadata") { metadataService.refreshItem(targetItem) }
            Divider()
            Button(isWatched ? "Mark as Unwatched" : "Mark as Watched") {
                appState.toggleWatched(path: targetItem.path, title: targetItem.title, watched: !isWatched)
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([targetItem.url])
            }
        }
        .task(id: targetItem.path) {
            if entry.metadata?.posterLocalPath == nil && entry.metadata?.backdropLocalPath == nil {
                localThumb = await ThumbnailService.shared.thumbnail(for: targetItem.url)
            }
        }
    }
}
