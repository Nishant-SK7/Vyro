import Foundation

/// Faithful Swift port of mpvEx's multi-pass Anime / Live-Action TrackSelector.
public struct SmartTrackSelector: Sendable {
    public struct SelectionResult: Equatable {
        public var audioTrackID: Int?
        public var subtitleTrackID: Int?

        public init(audioTrackID: Int? = nil, subtitleTrackID: Int? = nil) {
            self.audioTrackID = audioTrackID
            self.subtitleTrackID = subtitleTrackID
        }
    }

    public init() {}

    public func detectAnimeContext(
        path: String,
        title: String,
        filename: String,
        tracks: [TrackInfo]
    ) -> Bool {
        let lowerPath = path.lowercased()
        let lowerCombined = "\(path) \(title)".lowercased()

        let isLiveAction =
            lowerCombined.contains("live action") ||
            lowerCombined.contains("live-action") ||
            lowerCombined.contains("liveaction") ||
            lowerCombined.contains("drama") ||
            lowerCombined.contains("real person")
        if isLiveAction { return false }

        let crcRegex = try? NSRegularExpression(pattern: "\\[[0-9a-fA-F]{8}\\]")
        let crcTarget = "\(filename) \(title)"
        let crcMatch = crcRegex?.firstMatch(
            in: crcTarget,
            range: NSRange(crcTarget.startIndex..., in: crcTarget)
        ) != nil
        if crcMatch { return true }

        let isAnimeFolder =
            lowerPath.contains("/anime/") ||
            lowerPath.contains("donghua") ||
            lowerPath.contains("cartoon") ||
            lowerPath.contains("animation") ||
            lowerPath.contains("3d_anime")

        let syntaxRegex = try? NSRegularExpression(pattern: "\\[.*\\]")
        let hasBracketSyntax = syntaxRegex?.firstMatch(
            in: title,
            range: NSRange(title.startIndex..., in: title)
        ) != nil

        let hasJapaneseAudio = tracks.contains {
            $0.type == "audio" && ($0.lang.lowercased() == "jpn" || $0.lang.lowercased() == "ja")
        }

        return isAnimeFolder || hasJapaneseAudio || hasBracketSyntax
    }

    public func selectTracks(
        tracks: [TrackInfo],
        path: String,
        title: String,
        filename: String,
        preferredAudioLanguages: [String] = [],
        preferredSubtitleLanguages: [String] = ["eng", "en"],
        hasSavedState: Bool = false,
        currentAudioID: Int? = nil,
        currentSubtitleID: Int? = nil
    ) -> SelectionResult {
        let isVideo = tracks.contains { $0.type == "video" && !$0.isImage }
        guard isVideo else { return SelectionResult() }

        let chosenAid = chooseAudio(
            tracks: tracks.filter { $0.type == "audio" },
            preferredLanguages: preferredAudioLanguages.map { $0.lowercased() }.filter { !$0.isEmpty },
            hasSavedState: hasSavedState,
            currentAudioID: currentAudioID
        )

        let isAnime = detectAnimeContext(path: path, title: title, filename: filename, tracks: tracks)
        let prefSubs = preferredSubtitleLanguages.map { $0.lowercased() }.filter { !$0.isEmpty }
        let chosenSid = chooseSubtitle(
            tracks: tracks.filter { $0.type == "sub" },
            preferredLanguages: prefSubs.isEmpty ? ["eng", "en"] : prefSubs,
            isAnimeContext: isAnime,
            hasSavedState: hasSavedState,
            currentSubtitleID: currentSubtitleID
        )

        return SelectionResult(audioTrackID: chosenAid, subtitleTrackID: chosenSid)
    }

    private func chooseAudio(
        tracks: [TrackInfo],
        preferredLanguages: [String],
        hasSavedState: Bool,
        currentAudioID: Int?
    ) -> Int? {
        if hasSavedState, let currentAudioID, currentAudioID > 0 {
            return currentAudioID
        }
        let ignoreKeywords = ["commentary", "description", "adh", "comment", "extra"]

        for lang in preferredLanguages {
            if let match = tracks.first(where: { track in
                let tl = track.lang.lowercased()
                let title = track.title.lowercased()
                return (tl == lang || tl.hasPrefix(lang)) &&
                    ignoreKeywords.allSatisfy { !title.contains($0) }
            }) {
                return match.id
            }
        }

        if let currentAudioID, currentAudioID > 0 {
            return currentAudioID
        }

        return tracks.first { track in
            let title = track.title.lowercased()
            return ignoreKeywords.allSatisfy { !title.contains($0) }
        }?.id
    }

    private func chooseSubtitle(
        tracks: [TrackInfo],
        preferredLanguages: [String],
        isAnimeContext: Bool,
        hasSavedState: Bool,
        currentSubtitleID: Int?
    ) -> Int? {
        // Respect manual "Subtitles Off" saved state.
        if hasSavedState, currentSubtitleID == 0 {
            return 0
        }
        if hasSavedState, let currentSubtitleID, currentSubtitleID > 0 {
            return currentSubtitleID
        }

        // PASS 00: External subtitle override.
        if let external = tracks.first(where: { $0.isExternal }) {
            return external.id
        }

        // PASS A0: Single native default Japanese sub in anime context.
        if isAnimeContext {
            let defaults = tracks.filter { $0.isDefault }
            if defaults.count == 1, let single = defaults.first {
                let lang = single.lang.lowercased()
                if lang == "jpn" || lang == "ja" || lang == "jp" {
                    return single.id
                }
            }
        }

        // PASS A: Smart anime dialogue track.
        if isAnimeContext {
            for pref in preferredLanguages {
                if let match = tracks.first(where: { track in
                    let tl = track.lang.lowercased()
                    let title = track.title.lowercased()
                    return (tl == pref || tl.hasPrefix(pref)) &&
                        (title.contains("dialogue") || title.contains("full") || title.contains("script"))
                }) {
                    return match.id
                }
            }
        }

        // PASS B: Clean match excluding signs/songs/SDH/forced/karaoke.
        let ignoreSubs = ["signs", "songs", "lyrics", "forced", "sdh", "colored", "karaoke"]
        for pref in preferredLanguages {
            if let match = tracks.first(where: { track in
                let tl = track.lang.lowercased()
                let title = track.title.lowercased()
                return (tl == pref || tl.hasPrefix(pref)) &&
                    !track.isForced &&
                    !track.isHearingImpaired &&
                    ignoreSubs.allSatisfy { !title.contains($0) }
            }) {
                return match.id
            }
        }

        // PASS C: Last resort language match.
        for pref in preferredLanguages {
            if let match = tracks.first(where: { track in
                let tl = track.lang.lowercased()
                return tl == pref || tl.hasPrefix(pref)
            }) {
                return match.id
            }
        }

        return nil
    }
}
