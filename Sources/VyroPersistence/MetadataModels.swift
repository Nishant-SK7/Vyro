import Foundation

public struct MediaMetadataRecord: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case movie
        case tvShow
    }

    public enum Provider: String, Codable, Sendable {
        case tmdb
        case tvmaze
        case cinemeta
        case itunes
    }

    public enum Status: String, Codable, Sendable {
        case matched
        case notFound
    }

    public let id: String
    public var kind: Kind
    public var provider: Provider
    public var externalID: String
    public var status: Status
    public var title: String
    public var originalTitle: String
    public var tagline: String
    public var overview: String
    public var year: Int?
    public var releaseDate: String?
    public var runtimeMinutes: Int?
    public var certification: String?
    public var genres: [String]
    public var tmdbRating: Int?
    public var imdbRating: Double?
    public var rottenTomatoesRating: Int?
    public var audienceRating: Int?
    public var posterLocalPath: String?
    public var backdropLocalPath: String?
    public var logoLocalPath: String?
    public var totalSeasons: Int?
    public var totalEpisodes: Int?
    public var fetchedAt: Date

    public init(
        id: String,
        kind: Kind,
        provider: Provider,
        externalID: String,
        status: Status = .matched,
        title: String,
        originalTitle: String = "",
        tagline: String = "",
        overview: String = "",
        year: Int? = nil,
        releaseDate: String? = nil,
        runtimeMinutes: Int? = nil,
        certification: String? = nil,
        genres: [String] = [],
        tmdbRating: Int? = nil,
        imdbRating: Double? = nil,
        rottenTomatoesRating: Int? = nil,
        audienceRating: Int? = nil,
        posterLocalPath: String? = nil,
        backdropLocalPath: String? = nil,
        logoLocalPath: String? = nil,
        totalSeasons: Int? = nil,
        totalEpisodes: Int? = nil,
        fetchedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.provider = provider
        self.externalID = externalID
        self.status = status
        self.title = title
        self.originalTitle = originalTitle
        self.tagline = tagline
        self.overview = overview
        self.year = year
        self.releaseDate = releaseDate
        self.runtimeMinutes = runtimeMinutes
        self.certification = certification
        self.genres = genres
        self.tmdbRating = tmdbRating
        self.imdbRating = imdbRating
        self.rottenTomatoesRating = rottenTomatoesRating
        self.audienceRating = audienceRating
        self.posterLocalPath = posterLocalPath
        self.backdropLocalPath = backdropLocalPath
        self.logoLocalPath = logoLocalPath
        self.totalSeasons = totalSeasons
        self.totalEpisodes = totalEpisodes
        self.fetchedAt = fetchedAt
    }
}

public struct MediaEpisodeRecord: Identifiable, Equatable, Codable, Sendable {
    public var id: String { "\(metadataID)-s\(seasonNumber)e\(episodeNumber)" }
    public let metadataID: String
    public var seasonNumber: Int
    public var episodeNumber: Int
    public var title: String
    public var overview: String
    public var airDate: String?
    public var runtimeMinutes: Int?
    public var rating: Double?
    public var stillLocalPath: String?

    public init(
        metadataID: String,
        seasonNumber: Int,
        episodeNumber: Int,
        title: String,
        overview: String = "",
        airDate: String? = nil,
        runtimeMinutes: Int? = nil,
        rating: Double? = nil,
        stillLocalPath: String? = nil
    ) {
        self.metadataID = metadataID
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.overview = overview
        self.airDate = airDate
        self.runtimeMinutes = runtimeMinutes
        self.rating = rating
        self.stillLocalPath = stillLocalPath
    }
}

public struct MediaCastRecord: Identifiable, Equatable, Codable, Sendable {
    public var id: String { "\(metadataID)-\(isCrew ? "c" : "a")-\(sortOrder)-\(name)" }
    public let metadataID: String
    public var name: String
    public var role: String
    public var isCrew: Bool
    public var profileLocalPath: String?
    public var sortOrder: Int

    public init(
        metadataID: String,
        name: String,
        role: String,
        isCrew: Bool = false,
        profileLocalPath: String? = nil,
        sortOrder: Int
    ) {
        self.metadataID = metadataID
        self.name = name
        self.role = role
        self.isCrew = isCrew
        self.profileLocalPath = profileLocalPath
        self.sortOrder = sortOrder
    }
}

public struct MediaMetadataLink: Equatable, Codable, Sendable {
    public let mediaPath: String
    public let metadataID: String
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let updatedAt: Date

    public init(
        mediaPath: String,
        metadataID: String,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        updatedAt: Date = Date()
    ) {
        self.mediaPath = mediaPath
        self.metadataID = metadataID
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.updatedAt = updatedAt
    }
}

public struct ResolvedMediaBundle: Equatable, Sendable {
    public let metadata: MediaMetadataRecord
    public let link: MediaMetadataLink
    public let episodes: [MediaEpisodeRecord]
    public let cast: [MediaCastRecord]

    public init(
        metadata: MediaMetadataRecord,
        link: MediaMetadataLink,
        episodes: [MediaEpisodeRecord] = [],
        cast: [MediaCastRecord] = []
    ) {
        self.metadata = metadata
        self.link = link
        self.episodes = episodes
        self.cast = cast
    }

    public func episodeRecord(season: Int?, episode: Int?) -> MediaEpisodeRecord? {
        guard let season, let episode else { return nil }
        return episodes.first { $0.seasonNumber == season && $0.episodeNumber == episode }
    }
}
