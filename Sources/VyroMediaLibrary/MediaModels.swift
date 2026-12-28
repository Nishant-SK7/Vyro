import Foundation

public enum MediaCategory: String, CaseIterable, Identifiable, Codable {
    case all = "All"
    case films = "Films"
    case tvShows = "TV Shows"
    case anime = "Anime"
    case other = "Other"

    public var id: String { rawValue }
}

public enum MediaSortOption: String, CaseIterable, Identifiable {
    case titleAsc = "Title (A–Z)"
    case dateAddedDesc = "Date Added (Newest)"
    case dateModifiedDesc = "Date Modified"
    case sizeDesc = "File Size"

    public var id: String { rawValue }
}

public struct MediaItem: Identifiable, Equatable, Hashable {
    public var id: String { path }
    public let url: URL
    public let path: String
    public let fileName: String
    public let title: String
    public let year: String?
    public let folderPath: String
    public let fileSize: Int64
    public let dateModified: Date
    public let category: MediaCategory
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let parsedResolution: String?
    public let showKey: String?

    public var isTVEpisode: Bool {
        seasonNumber != nil && episodeNumber != nil
    }

    public init(
        url: URL,
        path: String,
        fileName: String,
        title: String,
        year: String? = nil,
        folderPath: String,
        fileSize: Int64,
        dateModified: Date,
        category: MediaCategory,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        parsedResolution: String? = nil,
        showKey: String? = nil
    ) {
        self.url = url
        self.path = path
        self.fileName = fileName
        self.title = title
        self.year = year
        self.folderPath = folderPath
        self.fileSize = fileSize
        self.dateModified = dateModified
        self.category = category
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.parsedResolution = parsedResolution
        self.showKey = showKey
    }

    public static let supportedExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "avi", "webm", "wmv", "flv", "ts", "m2ts",
        "mpg", "mpeg", "ogv", "3gp", "rmvb", "asf", "vob", "divx"
    ]

    public static let subtitleExtensions: Set<String> = [
        "srt", "ass", "ssa", "vtt", "sub", "sup", "idx"
    ]
}

public struct MediaInfoReport: Equatable {
    public let summary: String
    public let videoCodec: String?
    public let resolution: String?
    public let frameRate: String?
    public let audioSummary: String?
    public let bitRate: String?
    public let rawJSON: String

    public init(
        summary: String,
        videoCodec: String? = nil,
        resolution: String? = nil,
        frameRate: String? = nil,
        audioSummary: String? = nil,
        bitRate: String? = nil,
        rawJSON: String = ""
    ) {
        self.summary = summary
        self.videoCodec = videoCodec
        self.resolution = resolution
        self.frameRate = frameRate
        self.audioSummary = audioSummary
        self.bitRate = bitRate
        self.rawJSON = rawJSON
    }
}
