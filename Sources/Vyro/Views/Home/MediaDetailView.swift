import AppKit
import SwiftUI
import VyroDesignSystem
import VyroMediaLibrary
import VyroMPVCore
import VyroPersistence

/// Infuse-style detail screen for Movies and Grouped TV Series.
/// Displays full-bleed backdrop banner, transparent title logo, Play/Resume bar with progress,
/// circular action buttons, ratings badges (TMDB / IMDb / Rotten Tomatoes), grouped Season Episodes,
/// Cast & Crew portraits, and technical file details — all served strictly from local offline cache once fetched.
struct MediaDetailView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var metadataService: MetadataService
    @EnvironmentObject private var glassSettings: GlassSettings

    let entry: LibraryEntry

    @State private var selectedEpisodeID: String?
    @State private var overviewExpanded = false
    @State private var mediaInfo: MediaInfoReport?
    @State private var fallbackBackdrop: NSImage?

    private var liveEntry: LibraryEntry {
        // Re-resolve against current MetadataService state so newly fetched info pops in live!
        let all = appState.groupedEntries(category: .all, sort: .titleAsc, query: "")
        if let match = all.first(where: { $0.id == entry.id }) {
            return match
        }
        let paths = Set(entry.orderedMediaItems.map(\.path))
        if let byPath = all.first(where: { $0.orderedMediaItems.contains { paths.contains($0.path) } }) {
            return byPath
        }
        return entry
    }

    private var metadata: MediaMetadataRecord? {
        guard let m = liveEntry.metadata, m.status == .matched else { return nil }
        return m
    }

    private var castList: [MediaCastRecord] {
        guard let id = metadata?.id else { return [] }
        return metadataService.cast(for: id)
    }

    private var statesByPath: [String: PlaybackStateRecord] {
        Dictionary(uniqueKeysWithValues: appState.recentStates.map { ($0.mediaPath, $0) })
    }

    private var activeEpisode: GroupedEpisode? {
        guard case .series(_, _, _, let episodes) = liveEntry, !episodes.isEmpty else { return nil }
        if let id = selectedEpisodeID, let match = episodes.first(where: { $0.id == id }) {
            return match
        }
        return liveEntry.upNextEpisode(statesByPath: statesByPath) ?? episodes.first
    }

    private var activeMediaItem: MediaItem {
        activeEpisode?.item ?? liveEntry.primaryItem
    }

    private var activePlaybackState: PlaybackStateRecord? {
        statesByPath[activeMediaItem.path]
    }

    private var isWatched: Bool {
        activePlaybackState?.hasBeenWatched == true
    }

    private var isFavourite: Bool {
        appState.favouriteKeys.contains(liveEntry.id)
    }

    private var backdropImage: NSImage? {
        if let path = metadata?.backdropLocalPath, let img = NSImage(contentsOfFile: path) {
            return img
        }
        if let path = metadata?.posterLocalPath, let img = NSImage(contentsOfFile: path) {
            return img
        }
        return fallbackBackdrop
    }

    private var logoImage: NSImage? {
        guard let path = metadata?.logoLocalPath else { return nil }
        return NSImage(contentsOfFile: path)
    }

    private var activeOverview: String {
        if let epOverview = activeEpisode?.episodeMetadata?.overview, !epOverview.isEmpty {
            return epOverview
        }
        return metadata?.overview ?? ""
    }

    private var activeRuntimeMinutes: Int? {
        activeEpisode?.episodeMetadata?.runtimeMinutes ?? metadata?.runtimeMinutes
    }

    private var activeDateText: String? {
        if let air = activeEpisode?.episodeMetadata?.airDate, !air.isEmpty {
            return formatShortDate(air)
        }
        if let year = metadata?.year {
            return String(year)
        }
        return activeMediaItem.year
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    heroSection

                    VStack(alignment: .leading, spacing: 26) {
                        if case .series(_, _, _, let episodes) = liveEntry {
                            episodesShelf(episodes: episodes)
                        }

                        if !castList.isEmpty {
                            castShelf
                        }

                        fileTechnicalFooter
                    }
                    .padding(.horizontal, 36)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                }
                .background(PillScrollerAttachment(insets: NSEdgeInsets(top: 12, left: 0, bottom: 14, right: 3)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(VyroTheme.canvas)

            topBar
        }
        .background(VyroTheme.canvas)
        .onAppear {
            selectedEpisodeID = activeEpisode?.id
        }
        .task(id: activeMediaItem.path) {
            mediaInfo = await MediaInfoService.inspect(url: activeMediaItem.url)
            if metadata?.backdropLocalPath == nil && metadata?.posterLocalPath == nil {
                fallbackBackdrop = await ThumbnailService.shared.thumbnail(for: activeMediaItem.url)
            }
        }
    }

    // MARK: - Overlaid Top Bar (< Back + Title + Bookmark / Actions Pill)

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                appState.closeDetail()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .vyroGlass(glassSettings, cornerRadius: 17, tintOpacity: 0.45)
            }
            .buttonStyle(.plain)
            .help("Back")

            Text(liveEntry.displayTitle)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .vyroGlass(glassSettings, cornerRadius: 17, tintOpacity: 0.45)

            Spacer()

            HStack(spacing: 10) {
                Button {
                    appState.toggleFavourite(key: liveEntry.id)
                } label: {
                    Image(systemName: isFavourite ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(isFavourite ? VyroTheme.accent : .white)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help(isFavourite ? "Remove Bookmark" : "Bookmark")

                Menu {
                    Button {
                        metadataService.refreshItem(activeMediaItem)
                    } label: {
                        Label("Refresh Metadata", systemImage: "arrow.clockwise")
                    }
                    Button {
                        appState.openMediaItem(activeMediaItem, queue: liveEntry.orderedMediaItems, startFromBeginning: true)
                    } label: {
                        Label("Play from Beginning", systemImage: "gobackward")
                    }
                    Button {
                        appState.toggleWatched(
                            path: activeMediaItem.path,
                            title: activeMediaItem.title,
                            watched: !isWatched
                        )
                    } label: {
                        Label(isWatched ? "Mark as Unwatched" : "Mark as Watched", systemImage: isWatched ? "eye.slash" : "eye")
                    }
                    Divider()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([activeMediaItem.url])
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .vyroGlass(glassSettings, cornerRadius: 17, tintOpacity: 0.45)
        }
        .padding(.horizontal, 24)
        .padding(.top, 40)
        .background {
            HomeTitleBarDragArea()
                .padding(.top, -2)
        }
    }

    // MARK: - Full-Bleed Hero Banner + Logo + Action Controls + Synopsis + Ratings

    private var heroSection: some View {
        ZStack(alignment: .bottomLeading) {
            GeometryReader { geo in
                ZStack {
                    if let img = backdropImage {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                            .clipped()
                    } else {
                        LinearGradient(
                            colors: [Color(red: 0.14, green: 0.14, blue: 0.16), VyroTheme.canvas],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }

                    LinearGradient(
                        colors: [Color.black.opacity(0.45), Color.clear],
                        startPoint: .top,
                        endPoint: .init(x: 0.5, y: 0.25)
                    )

                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.28),
                            .init(color: VyroTheme.canvas.opacity(0.55), location: 0.62),
                            .init(color: VyroTheme.canvas.opacity(0.92), location: 0.85),
                            .init(color: VyroTheme.canvas, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .frame(height: 500)

            VStack(alignment: .leading, spacing: 18) {
                if let logoImage {
                    Image(nsImage: logoImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 340, maxHeight: 112, alignment: .leading)
                        .shadow(color: .black.opacity(0.65), radius: 14, y: 4)
                } else {
                    Text(liveEntry.displayTitle)
                        .font(.system(size: 40, weight: .heavy))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.75), radius: 12, y: 4)
                        .lineLimit(2)
                }

                HStack(alignment: .top, spacing: 32) {
                    VStack(alignment: .leading, spacing: 12) {
                        playResumeButton

                        HStack(spacing: 10) {
                            DetailCircleActionButton(
                                icon: isWatched ? "eye.fill" : "eye",
                                active: isWatched,
                                label: isWatched ? "Unwatched" : "Watched"
                            ) {
                                appState.toggleWatched(path: activeMediaItem.path, title: activeMediaItem.title, watched: !isWatched)
                            }
                            DetailCircleActionButton(
                                icon: isFavourite ? "star.fill" : "star",
                                active: isFavourite,
                                label: isFavourite ? "Unstar" : "Star"
                            ) {
                                appState.toggleFavourite(key: liveEntry.id)
                            }
                            DetailCircleActionButton(
                                icon: "gobackward",
                                active: false,
                                label: "Restart"
                            ) {
                                appState.openMediaItem(activeMediaItem, queue: liveEntry.orderedMediaItems, startFromBeginning: true)
                            }
                            DetailCircleActionButton(
                                icon: "arrow.clockwise",
                                active: metadataService.isSyncing,
                                label: "Refresh"
                            ) {
                                metadataService.refreshItem(activeMediaItem)
                            }
                            DetailCircleActionButton(
                                icon: "folder",
                                active: false,
                                label: "Show in Folder"
                            ) {
                                NSWorkspace.shared.activateFileViewerSelecting([activeMediaItem.url])
                            }
                        }
                    }
                    .frame(width: 248, alignment: .leading)

                    VStack(alignment: .leading, spacing: 8) {
                        if let ep = activeEpisode {
                            Text("\(ep.displayCode) - \(ep.displayTitle)")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                        }

                        metadataBadgesRow

                        if !activeOverview.isEmpty {
                            Text(activeOverview)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.86))
                                .lineLimit(overviewExpanded ? nil : 3)
                                .fixedSize(horizontal: false, vertical: true)
                            if activeOverview.count > 170 {
                                Button(overviewExpanded ? "LESS" : "MORE") {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        overviewExpanded.toggle()
                                    }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.62))
                            }
                        } else if !metadataService.isOnline && metadata == nil {
                            Text("Offline — info & artwork will download automatically when you reconnect.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(VyroTheme.textTertiary)
                        }

                        ratingsRow
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 36)
            .padding(.bottom, 22)
        }
        .frame(minHeight: 500)
    }

    private var playResumeButton: some View {
        let state = activePlaybackState
        let canResume = state != nil && state!.hasBeenWatched == false && state!.lastPosition > 3
        let progress = canResume ? (state?.progress ?? 0) : 0
        let label = canResume ? "Resume \(MPVEngine.formatTime(state!.lastPosition))" : "Play"

        return Button {
            appState.openMediaItem(activeMediaItem, queue: liveEntry.orderedMediaItems)
        } label: {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.white.opacity(canResume ? 0.30 : 0.72))
                    if canResume {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(Color.white.opacity(0.95))
                            .frame(width: max(36, geo.size.width * min(max(progress, 0.08), 1)))
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                    HStack {
                        Spacer()
                        Text(label)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(canResume ? .white : .black.opacity(0.88))
                            .shadow(color: canResume ? .black.opacity(0.45) : .clear, radius: 4)
                        Spacer()
                    }
                }
            }
            .frame(height: 44)
        }
        .buttonStyle(.plain)
    }

    private struct DetailCircleActionButton: View {
        let icon: String
        let active: Bool
        let label: String
        let action: () -> Void
        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? VyroTheme.accent : .white.opacity(isHovered ? 1.0 : 0.9))
                    .frame(width: 40, height: 40)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(active ? (isHovered ? 0.28 : 0.22) : (isHovered ? 0.20 : 0.12)))
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(isHovered ? 0.30 : 0.18), lineWidth: 1)
                            )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.14)) {
                    isHovered = hovering
                }
            }
            .overlay(alignment: .bottom) {
                if isHovered {
                    Text(label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.black.opacity(0.82))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                                )
                        )
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        .offset(y: 28)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                }
            }
            .zIndex(isHovered ? 10 : 0)
        }
    }

    private var metadataBadgesRow: some View {
        HStack(spacing: 10) {
            if let min = activeRuntimeMinutes, min > 0 {
                Text(formatRuntime(min))
            }
            if let dateText = activeDateText, !dateText.isEmpty {
                Text(dateText)
            }
            if let cert = metadata?.certification, !cert.isEmpty {
                Text(cert)
                    .font(.system(size: 10.5, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
            }
            if let res = activeMediaItem.parsedResolution ?? mediaInfo?.resolution {
                Text(res)
            }
            if let genres = metadata?.genres, !genres.isEmpty {
                Text(genres.prefix(4).joined(separator: ", "))
                    .lineLimit(1)
            }
        }
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.76))
    }

    @ViewBuilder
    private var ratingsRow: some View {
        let hasTMDB = metadata?.tmdbRating != nil
        let hasIMDb = metadata?.imdbRating != nil
        let hasRT = metadata?.rottenTomatoesRating != nil
        let hasAud = metadata?.audienceRating != nil

        if hasTMDB || hasIMDb || hasRT || hasAud {
            HStack(spacing: 14) {
                if let tmdb = metadata?.tmdbRating {
                    HStack(spacing: 5) {
                        Text(metadata?.provider == .tvmaze ? "TVM" : "TMDB")
                            .font(.system(size: 8.5, weight: .black))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(red: 0.01, green: 0.80, blue: 0.65)))
                        Text("\(tmdb)%")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                if let imdb = metadata?.imdbRating {
                    HStack(spacing: 5) {
                        Text("IMDb")
                            .font(.system(size: 9, weight: .black))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color(red: 0.96, green: 0.77, blue: 0.10)))
                        Text(String(format: "%.1f", imdb))
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                if let rt = metadata?.rottenTomatoesRating {
                    HStack(spacing: 4) {
                        Image(systemName: rt >= 60 ? "seal.fill" : "seal")
                            .font(.system(size: 11))
                            .foregroundStyle(rt >= 60 ? .red : .green)
                        Text("\(rt)%")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                if let aud = metadata?.audienceRating {
                    HStack(spacing: 4) {
                        Text("MC")
                            .font(.system(size: 8.5, weight: .black))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color.green.opacity(0.85)))
                        Text("\(aud)")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .padding(.top, 4)
        }
    }

    // MARK: - Grouped TV Season Episodes Shelf

    private func episodesShelf(episodes: [GroupedEpisode]) -> some View {
        let seasons = Dictionary(grouping: episodes, by: \.seasonNumber)
        let sortedSeasons = seasons.keys.sorted()

        return VStack(alignment: .leading, spacing: 18) {
            ForEach(sortedSeasons, id: \.self) { seasonNum in
                let seasonEps = (seasons[seasonNum] ?? []).sorted { $0.episodeNumber < $1.episodeNumber }
                VStack(alignment: .leading, spacing: 12) {
                    Text(sortedSeasons.count == 1 ? liveEntry.displayTitle : "Season \(seasonNum)")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(seasonEps) { ep in
                                EpisodeTileView(
                                    episode: ep,
                                    isSelected: ep.id == activeEpisode?.id,
                                    state: statesByPath[ep.item.path],
                                    onSelect: {
                                        selectedEpisodeID = ep.id
                                    },
                                    onPlay: {
                                        selectedEpisodeID = ep.id
                                        appState.openMediaItem(ep.item, queue: episodes.map(\.item))
                                    }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Cast & Crew Row

    private var castShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cast and Crew")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(castList) { person in
                        VStack(alignment: .leading, spacing: 6) {
                            Group {
                                if let p = person.profileLocalPath, let img = NSImage(contentsOfFile: p) {
                                    Image(nsImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } else {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.08))
                                        .overlay(
                                            Text(initials(for: person.name))
                                                .font(.system(size: 20, weight: .bold))
                                                .foregroundStyle(.white.opacity(0.5))
                                        )
                                }
                            }
                            .frame(width: 82, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                            )

                            Text(person.name)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)

                            if !person.role.isEmpty {
                                Text(person.role)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(VyroTheme.textTertiary)
                                    .lineLimit(2)
                            }
                        }
                        .frame(width: 82, alignment: .leading)
                    }
                }
            }
        }
    }

    // MARK: - Bottom Technical File Footer

    private var fileTechnicalFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("on Mac")
                .font(.system(size: 11))
                .foregroundStyle(VyroTheme.textTertiary)
            HStack {
                Text(activeMediaItem.fileName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 16)
                Text(technicalSummaryLine)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
        .padding(.top, 8)
    }

    private var technicalSummaryLine: String {
        var parts: [String] = []
        parts.append(ByteCountFormatter.string(fromByteCount: activeMediaItem.fileSize, countStyle: .file))
        if let info = mediaInfo {
            if let codec = info.videoCodec, !codec.isEmpty { parts.append(codec.uppercased()) }
            if let res = info.resolution, !res.isEmpty { parts.append("(\(res))") }
            if let aud = info.audioSummary, !aud.isEmpty { parts.append(aud) }
            if let br = info.bitRate, !br.isEmpty { parts.append(br) }
            if let fps = info.frameRate, !fps.isEmpty { parts.append(fps) }
        }
        return parts.joined(separator: "  ")
    }

    private func formatRuntime(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 && m > 0 { return "\(h) hr \(m) min" }
        if h > 0 { return "\(h) hr" }
        return "\(m) min"
    }

    private func formatShortDate(_ iso: String) -> String {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: String(iso.prefix(10))) else { return iso }
        let out = DateFormatter()
        out.dateFormat = "d MMM yyyy"
        return out.string(from: date)
    }

    private func initials(for name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined()
    }
}

private struct EpisodeTileView: View {
    let episode: GroupedEpisode
    let isSelected: Bool
    let state: PlaybackStateRecord?
    let onSelect: () -> Void
    let onPlay: () -> Void

    @State private var localThumb: NSImage?
    @State private var isHovered = false

    private var stillImage: NSImage? {
        if let p = episode.episodeMetadata?.stillLocalPath, let img = NSImage(contentsOfFile: p) {
            return img
        }
        return localThumb
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .frame(width: 192, height: 108)
                    .overlay {
                        if let stillImage {
                            Image(nsImage: stillImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Rectangle()
                                .fill(VyroTheme.surfaceElevated)
                                .overlay(Image(systemName: "tv").foregroundStyle(VyroTheme.textTertiary))
                        }
                    }
                    .clipped()

                if isHovered {
                    Color.black.opacity(0.32)
                        .overlay(
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 32))
                                .foregroundStyle(.white.opacity(0.92))
                        )
                }

                if let state, state.progress > 0.01 && !state.hasBeenWatched {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white.opacity(0.24)).frame(height: 3.5)
                        Rectangle().fill(VyroTheme.accent).frame(width: 192 * min(max(state.progress, 0), 1), height: 3.5)
                    }
                }
            }
            .frame(width: 192, height: 108)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? VyroTheme.accent : Color.white.opacity(0.10), lineWidth: isSelected ? 2.5 : 1)
            )

            Text("\(episode.episodeNumber). \(episode.displayTitle)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(width: 192, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { onPlay() }
        .onTapGesture(count: 1) { onSelect() }
        .task(id: episode.item.path) {
            if episode.episodeMetadata?.stillLocalPath == nil {
                localThumb = await ThumbnailService.shared.thumbnail(for: episode.item.url)
            }
        }
    }
}
