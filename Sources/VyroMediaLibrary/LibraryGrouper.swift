import Foundation
import VyroPersistence

public struct GroupedEpisode: Identifiable, Equatable {
    public var id: String { item.path }
    public let item: MediaItem
    public let seasonNumber: Int
    public let episodeNumber: Int
    public let episodeMetadata: MediaEpisodeRecord?

    public var displayCode: String {
        "S\(seasonNumber) • E\(episodeNumber)"
    }

    public var displayTitle: String {
        if let metaTitle = episodeMetadata?.title, !metaTitle.isEmpty {
            return metaTitle
        }
        return "Episode \(episodeNumber)"
    }

    public init(
        item: MediaItem,
        seasonNumber: Int,
        episodeNumber: Int,
        episodeMetadata: MediaEpisodeRecord? = nil
    ) {
        self.item = item
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.episodeMetadata = episodeMetadata
    }
}

public enum LibraryEntry: Identifiable, Equatable {
    case movie(item: MediaItem, metadata: MediaMetadataRecord?)
    case series(id: String, title: String, metadata: MediaMetadataRecord?, episodes: [GroupedEpisode])

    public var id: String {
        switch self {
        case .movie(let item, _):
            return "movie:\(item.path)"
        case .series(let id, _, _, _):
            return "series:\(id)"
        }
    }

    public var displayTitle: String {
        switch self {
        case .movie(let item, let meta):
            return meta?.title.isEmpty == false ? meta!.title : item.title
        case .series(_, let title, let meta, _):
            return meta?.title.isEmpty == false ? meta!.title : title
        }
    }

    public var metadata: MediaMetadataRecord? {
        switch self {
        case .movie(_, let meta), .series(_, _, let meta, _):
            return meta
        }
    }

    public var subtitleText: String {
        switch self {
        case .movie(let item, let meta):
            if let year = meta?.year {
                return String(year)
            }
            return item.year ?? item.category.rawValue
        case .series(_, _, let meta, let episodes):
            let seasons = Set(episodes.map { $0.seasonNumber }).count
            if seasons == 1 {
                return episodes.count == 1 ? "1 Season • 1 Episode" : "1 Season • \(episodes.count) Episodes"
            }
            if let totalSeasons = meta?.totalSeasons, totalSeasons > 1 {
                return "\(totalSeasons) Seasons"
            }
            return "\(seasons) Seasons • \(episodes.count) Episodes"
        }
    }

    public var primaryItem: MediaItem {
        switch self {
        case .movie(let item, _): return item
        case .series(_, _, _, let episodes): return episodes.first!.item
        }
    }

    public var latestModified: Date {
        switch self {
        case .movie(let item, _):
            return item.dateModified
        case .series(_, _, _, let episodes):
            return episodes.map(\.item.dateModified).max() ?? Date.distantPast
        }
    }

    public var totalFileSize: Int64 {
        switch self {
        case .movie(let item, _):
            return item.fileSize
        case .series(_, _, _, let episodes):
            return episodes.reduce(0) { $0 + $1.item.fileSize }
        }
    }

    public var isTVSeries: Bool {
        if case .series = self { return true }
        return false
    }

    public var orderedMediaItems: [MediaItem] {
        switch self {
        case .movie(let item, _):
            return [item]
        case .series(_, _, _, let episodes):
            return episodes.map(\.item)
        }
    }

    public func upNextEpisode(statesByPath: [String: PlaybackStateRecord]) -> GroupedEpisode? {
        guard case .series(_, _, _, let episodes) = self, !episodes.isEmpty else { return nil }
        // Prefer the most recently played in-progress episode.
        let inProgress = episodes.filter { ep in
            guard let s = statesByPath[ep.item.path] else { return false }
            return !s.hasBeenWatched && s.progress > 0.01
        }
        if let latest = inProgress.max(by: {
            (statesByPath[$0.item.path]?.updatedAt ?? .distantPast) < (statesByPath[$1.item.path]?.updatedAt ?? .distantPast)
        }) {
            return latest
        }
        // Otherwise first unwatched episode in proper (season, episode) order.
        if let nextUnwatched = episodes.first(where: { statesByPath[$0.item.path]?.hasBeenWatched != true }) {
            return nextUnwatched
        }
        return episodes.first
    }
}

public enum LibraryGrouper {
    public static func group(
        items: [MediaItem],
        links: [String: MediaMetadataLink],
        metadataByID: [String: MediaMetadataRecord],
        episodesByMetadataID: [String: [MediaEpisodeRecord]],
        sort: MediaSortOption = .titleAsc,
        category: MediaCategory = .all,
        query: String = ""
    ) -> [LibraryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        var seriesBuckets: [String: (title: String, metadata: MediaMetadataRecord?, episodes: [GroupedEpisode])] = [:]
        var entries: [LibraryEntry] = []

        for item in items {
            let link = links[item.path]
            let meta = link.flatMap { metadataByID[$0.metadataID] }

            // Category filter (respects matched metadata kind or local category)
            if category != .all {
                let effectiveCategory: MediaCategory
                if item.category == .anime {
                    effectiveCategory = .anime
                } else if meta?.kind == .tvShow || item.isTVEpisode {
                    effectiveCategory = .tvShows
                } else if meta?.kind == .movie {
                    effectiveCategory = .films
                } else {
                    effectiveCategory = item.category
                }
                if effectiveCategory != category { continue }
            }

            let isSeriesItem = (meta?.kind == .tvShow) || item.isTVEpisode
            if isSeriesItem {
                let bucketKey: String
                if let meta, meta.kind == .tvShow {
                    bucketKey = meta.id
                } else if let showKey = item.showKey, !showKey.isEmpty {
                    bucketKey = "local:\(showKey)"
                } else {
                    bucketKey = "local:\(FilenameParser.normalizeKey(item.title))"
                }

                let season = link?.seasonNumber ?? item.seasonNumber ?? 1
                let episode = link?.episodeNumber ?? item.episodeNumber ?? 1
                let epMeta = meta.flatMap { m in
                    episodesByMetadataID[m.id]?.first { $0.seasonNumber == season && $0.episodeNumber == episode }
                }

                let groupedEp = GroupedEpisode(
                    item: item,
                    seasonNumber: season,
                    episodeNumber: episode,
                    episodeMetadata: epMeta
                )

                if var existing = seriesBuckets[bucketKey] {
                    existing.episodes.append(groupedEp)
                    if existing.metadata == nil && meta != nil {
                        existing.metadata = meta
                    }
                    seriesBuckets[bucketKey] = existing
                } else {
                    let displayTitle = (meta?.title.isEmpty == false ? meta!.title : item.title)
                    seriesBuckets[bucketKey] = (title: displayTitle, metadata: meta, episodes: [groupedEp])
                }
            } else {
                entries.append(.movie(item: item, metadata: meta))
            }
        }

        for (bucketKey, bucket) in seriesBuckets {
            let sortedEps = bucket.episodes.sorted { lhs, rhs in
                if lhs.seasonNumber != rhs.seasonNumber { return lhs.seasonNumber < rhs.seasonNumber }
                if lhs.episodeNumber != rhs.episodeNumber { return lhs.episodeNumber < rhs.episodeNumber }
                return lhs.item.fileName.localizedCaseInsensitiveCompare(rhs.item.fileName) == .orderedAscending
            }
            entries.append(.series(id: bucketKey, title: bucket.title, metadata: bucket.metadata, episodes: sortedEps))
        }

        if !trimmed.isEmpty {
            entries = entries.filter { entry in
                if entry.displayTitle.localizedCaseInsensitiveContains(trimmed) { return true }
                if let ov = entry.metadata?.overview, ov.localizedCaseInsensitiveContains(trimmed) { return true }
                return entry.orderedMediaItems.contains {
                    $0.title.localizedCaseInsensitiveContains(trimmed) ||
                    $0.fileName.localizedCaseInsensitiveContains(trimmed)
                }
            }
        }

        switch sort {
        case .titleAsc:
            return entries.sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
        case .dateAddedDesc, .dateModifiedDesc:
            return entries.sorted { $0.latestModified > $1.latestModified }
        case .sizeDesc:
            return entries.sorted { $0.totalFileSize > $1.totalFileSize }
        }
    }
}
