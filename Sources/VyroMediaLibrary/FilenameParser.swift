import Foundation

public struct ParsedMediaFilename: Equatable {
    public enum Kind: String, Equatable, Codable {
        case movie
        case episode
    }

    public let kind: Kind
    public let title: String
    public let fallbackTitles: [String]
    public let year: Int?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let resolution: String?
    public let normalizedShowKey: String?

    public init(
        kind: Kind,
        title: String,
        fallbackTitles: [String] = [],
        year: Int? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        resolution: String? = nil,
        normalizedShowKey: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.fallbackTitles = fallbackTitles
        self.year = year
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.resolution = resolution
        self.normalizedShowKey = normalizedShowKey
    }
}

/// Parses real-world movie, TV series, and anime filenames into clean search queries,
/// season/episode numbers, release years, and resolution tags.
public enum FilenameParser {
    private static let noiseTokenRegex = try! NSRegularExpression(
        pattern: #"\b(?:2160p|1080p|720p|480p|360p|4k|uhd|fhd|hd|sd|hdr10\+?|hdr|dv|dovi|web[\s\-]?dl|webrip|web|bluray|blu[\s\-]?ray|bdrip|brrip|hdrip|dvdrip|remux|hdtv|x264|x265|h\.?264|h\.?265|hevc|av1|xvid|divx|10bit|8bit|aac\d*(?:\.\d+)?|ac3|eac3|ddp?\d*(?:\.\d+)?|dts(?:\-?hd)?|truehd|atmos|flac|mp3|opus|esubs?|msubs?|subs?|subbed|dubbed|dual[\s\-]?audio|multi|hindi|english|eng|tam|tamil|tel|telugu|mal|malayalam|kan|kannada|jpn|japanese|korean|kor|spanish|spa|french|fre|german|ger|extended|unrated|directors[\s\-]?cut|repack|proper|internal|imax|hdhub4u(?:\.\w+)?|yts(?:\.\w+)?|rarbg|psa|ettv|eztv|amzn|nf|dsnp|atvp|hmax|max)\b"#,
        options: [.caseInsensitive]
    )

    private static let resolutionRegex = try! NSRegularExpression(
        pattern: #"\b(2160p|1080p|720p|480p|360p|4k|8k)\b"#,
        options: [.caseInsensitive]
    )

    private static let sxeRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\.\-_\(\[])[sS](\d{1,2})[\s\.\-_]?[eE](\d{1,3})(?:[\s\.\-_]?[eE]\d{1,3})*(?:$|[\s\.\-_\)\]])"#,
        options: []
    )

    private static let xEpisodeRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\.\-_\(\[])(\d{1,2})x(\d{2,3})(?:$|[\s\.\-_\)\]])"#,
        options: [.caseInsensitive]
    )

    private static let seasonWordRegex = try! NSRegularExpression(
        pattern: #"\bseason[\s\.\-_]?(\d{1,2})[\s\.\-_]*(?:episode|ep)[\s\.\-_]?(\d{1,3})\b"#,
        options: [.caseInsensitive]
    )

    private static let episodeWordRegex = try! NSRegularExpression(
        pattern: #"\b(?:episode|ep)[\s\.\-_]?(\d{1,3})\b"#,
        options: [.caseInsensitive]
    )

    private static let animeDashRegex = try! NSRegularExpression(
        pattern: #"^\[[^\]]+\]\s*(.+?)\s*[\-–—]\s*(\d{1,3})(?:\s*v\d)?(?:\s|$|\[|\()"#,
        options: []
    )

    private static let yearRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\.\-_\(\[])((?:19|20)\d{2})(?:$|[\s\.\-_\)\]])"#,
        options: []
    )

    private static let bracketGroupRegex = try! NSRegularExpression(
        pattern: #"\[[^\]]*\]"#,
        options: []
    )

    private static let parenCopyRegex = try! NSRegularExpression(
        pattern: #"\s*\(\d{1,2}\)\s*$"#,
        options: []
    )

    public static func parse(fileName: String, folderName: String? = nil) -> ParsedMediaFilename {
        let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        let resolution = extractResolution(from: stem)

        // Check anime fansub pattern first: "[Group] Show Name - 01 [CRC32]"
        if let animeMatch = firstMatch(animeDashRegex, in: stem),
           let titleRange = Range(animeMatch.range(at: 1), in: stem),
           let epRange = Range(animeMatch.range(at: 2), in: stem),
           let epNum = Int(stem[epRange]) {
            let rawTitle = String(stem[titleRange])
            let (cleanTitle, year) = cleanTitleAndYear(rawTitle)
            let key = normalizeKey(cleanTitle)
            return ParsedMediaFilename(
                kind: .episode,
                title: cleanTitle,
                fallbackTitles: buildFallbackTitles(from: cleanTitle),
                year: year,
                seasonNumber: 1,
                episodeNumber: epNum,
                resolution: resolution,
                normalizedShowKey: key
            )
        }

        // Standard TV episode patterns: S01E01, 1x02, Season 1 Episode 2
        if let (season, episode, matchStart) = extractSeasonEpisode(from: stem) {
            let prefix = String(stem[..<matchStart])
            var (showTitle, year) = cleanTitleAndYear(prefix)
            if showTitle.count < 2, let folderName, !folderName.isEmpty {
                let fallback = cleanTitleAndYear(folderName)
                if !fallback.0.isEmpty {
                    showTitle = fallback.0
                    year = year ?? fallback.1
                }
            }
            let key = normalizeKey(showTitle)
            return ParsedMediaFilename(
                kind: .episode,
                title: showTitle,
                fallbackTitles: buildFallbackTitles(from: showTitle),
                year: year,
                seasonNumber: season,
                episodeNumber: episode,
                resolution: resolution,
                normalizedShowKey: key
            )
        }

        // Loose "Episode 03" / "Ep 03" pattern
        if let match = firstMatch(episodeWordRegex, in: stem),
           let fullRange = Range(match.range, in: stem),
           let epRange = Range(match.range(at: 1), in: stem),
           let epNum = Int(stem[epRange]) {
            let prefix = String(stem[..<fullRange.lowerBound])
            let (showTitle, year) = cleanTitleAndYear(prefix)
            if showTitle.count >= 2 {
                let key = normalizeKey(showTitle)
                return ParsedMediaFilename(
                    kind: .episode,
                    title: showTitle,
                    fallbackTitles: buildFallbackTitles(from: showTitle),
                    year: year,
                    seasonNumber: 1,
                    episodeNumber: epNum,
                    resolution: resolution,
                    normalizedShowKey: key
                )
            }
        }

        // Movie fallback
        let (movieTitle, year) = cleanTitleAndYear(stem)
        return ParsedMediaFilename(
            kind: .movie,
            title: movieTitle,
            fallbackTitles: buildFallbackTitles(from: movieTitle),
            year: year,
            seasonNumber: nil,
            episodeNumber: nil,
            resolution: resolution,
            normalizedShowKey: nil
        )
    }

    public static func normalizeKey(_ title: String) -> String {
        let lower = title.lowercased()
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: "-", options: .regularExpression)
        return lower.isEmpty ? "unknown" : lower
    }

    private static func extractResolution(from text: String) -> String? {
        guard let match = firstMatch(resolutionRegex, in: text),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let raw = text[range].lowercased()
        return raw == "4k" ? "4K" : (raw == "8k" ? "8K" : raw)
    }

    private static func extractSeasonEpisode(from text: String) -> (Int, Int, String.Index)? {
        for regex in [sxeRegex, xEpisodeRegex, seasonWordRegex] {
            if let match = firstMatch(regex, in: text),
               let fullRange = Range(match.range, in: text),
               let sRange = Range(match.range(at: 1), in: text),
               let eRange = Range(match.range(at: 2), in: text),
               let season = Int(text[sRange]),
               let episode = Int(text[eRange]) {
                return (season, episode, fullRange.lowerBound)
            }
        }
        return nil
    }

    private static func cleanTitleAndYear(_ raw: String) -> (String, Int?) {
        var s = raw
        // Drop trailing copy counters like " (1)"
        s = replaceAll(parenCopyRegex, in: s, with: "")
        // Drop bracketed tags like "[HorribleSubs]" or "[1080p]"
        s = replaceAll(bracketGroupRegex, in: s, with: " ")
        // Preserve hyphenated words like "Spider-Man" / "Spider-Verse" by converting dots & underscores first.
        s = s.replacingOccurrences(of: ".", with: " ")
             .replacingOccurrences(of: "_", with: " ")
        // Collapse repeated spaces
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
             .trimmingCharacters(in: .whitespacesAndNewlines)

        // Find the earliest release year (ignore leading year-like titles like "1917" or "2001" if at index 0)
        var year: Int?
        let yearMatches = yearRegex.matches(in: s, range: NSRange(s.startIndex..., in: s))
        for match in yearMatches {
            guard let yRange = Range(match.range(at: 1), in: s),
                  let yVal = Int(s[yRange]),
                  yVal >= 1920 && yVal <= 2035 else { continue }
            let charOffset = s.distance(from: s.startIndex, to: yRange.lowerBound)
            if charOffset > 0 {
                year = yVal
                let prefix = String(s[..<yRange.lowerBound])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " -–—([{."))
                if prefix.count >= 2 {
                    s = prefix
                }
                break
            }
        }

        // Cut at the first noise token (e.g., 720p, 1080p, BluRay, WEB-DL, x264)
        if let noiseMatch = firstMatch(noiseTokenRegex, in: s),
           let nRange = Range(noiseMatch.range, in: s) {
            let prefix = String(s[..<nRange.lowerBound])
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–—([{."))
            if prefix.count >= 2 {
                s = prefix
            }
        }

        // Clean leftover trailing punctuation or unmatched brackets
        s = s.replacingOccurrences(of: "\\(\\s*\\)", with: "", options: .regularExpression)
             .trimmingCharacters(in: CharacterSet(charactersIn: " -–—([{."))
             .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)

        if s.isEmpty {
            s = raw.replacingOccurrences(of: ".", with: " ")
                   .replacingOccurrences(of: "_", with: " ")
                   .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (s, year)
    }

    /// Generates progressive shorter candidate queries for cases like
    /// "Harry Potter and the Philosophers Stone" -> ["Harry Potter and the Philosophers Stone", "Harry Potter"].
    private static func buildFallbackTitles(from title: String) -> [String] {
        let separators = [" and the ", " - ", ": "]
        var out: [String] = []
        for sep in separators {
            if let range = title.range(of: sep, options: .caseInsensitive) {
                let candidate = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.count >= 3 && candidate.lowercased() != title.lowercased() && !out.contains(candidate) {
                    out.append(candidate)
                }
            }
        }
        let words = title.split(separator: " ")
        if words.count >= 4 {
            let firstTwo = words.prefix(2).joined(separator: " ")
            if firstTwo.count >= 4 && !out.contains(firstTwo) && firstTwo.lowercased() != title.lowercased() {
                out.append(firstTwo)
            }
        }
        return out
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func replaceAll(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
