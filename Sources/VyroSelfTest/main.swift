import VyroMediaLibrary
import VyroMPVCore
import VyroPersistence
import VyroPermissions
import Foundation

var passed = 0
var failed = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("FAIL [\(URL(fileURLWithPath: file).lastPathComponent):\(line)] \(message)")
    }
}

// 1. FolderPermissionTests
do {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vyro_perm_\(UUID().uuidString)")
    let movies = tmp.appendingPathComponent("Movies", isDirectory: true)
    let movies2 = tmp.appendingPathComponent("Movies2", isDirectory: true)
    let nested = movies.appendingPathComponent("SciFi/Dune.mkv")
    try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: movies2, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let roots = [movies.path]
    expect(PathAccessValidator.isPath(movies, insideAllowedRoots: roots), "allowed root itself should be allowed")
    expect(PathAccessValidator.isPath(nested, insideAllowedRoots: roots), "nested path should be allowed")
    expect(!PathAccessValidator.isPath(movies2, insideAllowedRoots: roots), "prefix sibling Movies2 must be blocked")
    expect(!PathAccessValidator.isPath(movies2.appendingPathComponent("clip.mp4"), insideAllowedRoots: roots), "sibling child must be blocked")

    let secret = tmp.appendingPathComponent("Secret", isDirectory: true)
    let secretFile = secret.appendingPathComponent("private.mkv")
    let escapeLink = movies.appendingPathComponent("escape.mkv")
    try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: secretFile)
    try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: secretFile)
    let traversal = movies.appendingPathComponent("../Secret/private.mkv")
    expect(!PathAccessValidator.isPath(traversal, insideAllowedRoots: roots), "parent traversal must be blocked")
    expect(!PathAccessValidator.isPath(escapeLink, insideAllowedRoots: roots), "symlink escape must be blocked")

    let canonicalSecret = PathAccessValidator.canonicalize(secretFile)
    expect(PathAccessValidator.isSingleFile(secretFile, matching: [canonicalSecret]), "single-file grant matches exact file")
    expect(!PathAccessValidator.isSingleFile(movies, matching: [canonicalSecret]), "single-file grant must not expose folder")
    print("✓ FolderPermission checks completed")
} catch {
    failed += 1
    print("FAIL FolderPermission setup error: \(error)")
}

// 2. SmartTrackSelectorTests
do {
    let selector = SmartTrackSelector()
    let extRes = selector.selectTracks(
        tracks: [
            TrackInfo(id: 1, type: "video"),
            TrackInfo(id: 2, type: "audio", lang: "jpn"),
            TrackInfo(id: 3, type: "sub", lang: "eng", title: "Full Dialogue"),
            TrackInfo(id: 4, type: "sub", lang: "eng", title: "Custom", isExternal: true)
        ],
        path: "/Anime/Show/ep1.mkv",
        title: "[Group] Show - 01 [ABCD1234]",
        filename: "ep1.mkv"
    )
    expect(extRes.subtitleTrackID == 4, "external sub should win")

    let offRes = selector.selectTracks(
        tracks: [
            TrackInfo(id: 1, type: "video"),
            TrackInfo(id: 2, type: "audio", lang: "eng"),
            TrackInfo(id: 3, type: "sub", lang: "eng", title: "Full")
        ],
        path: "/Movies/Film.mkv",
        title: "Film",
        filename: "Film.mkv",
        hasSavedState: true,
        currentAudioID: 2,
        currentSubtitleID: 0
    )
    expect(offRes.subtitleTrackID == 0, "manual subtitles-off state must be preserved")
    expect(offRes.audioTrackID == 2, "saved audio track must be preserved")

    let cleanRes = selector.selectTracks(
        tracks: [
            TrackInfo(id: 1, type: "video"),
            TrackInfo(id: 2, type: "audio", lang: "jpn"),
            TrackInfo(id: 3, type: "sub", lang: "eng", title: "Signs & Songs"),
            TrackInfo(id: 4, type: "sub", lang: "eng", title: "English")
        ],
        path: "/Anime/Test/01.mkv",
        title: "Test [1234ABCD]",
        filename: "01.mkv"
    )
    expect(cleanRes.subtitleTrackID == 4, "signs/songs should be skipped")

    let dialogueRes = selector.selectTracks(
        tracks: [
            TrackInfo(id: 1, type: "video"),
            TrackInfo(id: 2, type: "audio", lang: "jpn"),
            TrackInfo(id: 3, type: "sub", lang: "eng", title: "Honorifics"),
            TrackInfo(id: 4, type: "sub", lang: "eng", title: "Full Dialogue")
        ],
        path: "/Anime/Show/01.mkv",
        title: "Show [DEADBEEF]",
        filename: "01.mkv"
    )
    expect(dialogueRes.subtitleTrackID == 4, "anime dialogue track should win")

    let isLive = selector.detectAnimeContext(
        path: "/Movies/Live Action Drama/ep1.mkv",
        title: "Live-Action [12345678]",
        filename: "ep1.mkv",
        tracks: [TrackInfo(id: 1, type: "video"), TrackInfo(id: 2, type: "audio", lang: "jpn")]
    )
    expect(!isLive, "live action should override anime detection")
    print("✓ SmartTrackSelector checks completed")
}

// 3. Anime4KManagerTests
do {
    let manager = Anime4KManager()
    expect(manager.shaderChain(mode: .off, quality: .high).isEmpty, "OFF mode must return empty chain")
    for mode in Anime4KManager.Mode.allCases where mode != .off {
        for quality in Anime4KManager.Quality.allCases {
            let chain = manager.shaderChain(mode: mode, quality: quality)
            expect(!chain.isEmpty, "chain should exist for \(mode) \(quality)")
            let parts = chain.components(separatedBy: ":")
            expect(parts.first?.hasSuffix("Anime4K_Clamp_Highlights.glsl") == true, "chain starts with Clamp_Highlights")
        }
    }
    print("✓ Anime4KManager checks completed (18 mode×quality chains verified)")
}

// 4. M3UParser & Categorizer tests
do {
    let sample = """
    #EXTM3U
    #EXTINF:125,First Clip
    /Movies/first.mkv
    #EXTINF:-1,Stream Channel
    https://example.com/live.m3u8
    """
    let parsed = M3UParser.parse(sample)
    expect(parsed.count == 2, "expected 2 M3U entries")
    expect(M3UParser.parse(M3UParser.serialize(parsed)) == parsed, "M3U round-trip must match")
    expect(MediaLibraryService.categorize(path: "/Users/me/Anime/Show/ep1 [ABCD1234].mkv", fileName: "ep1 [ABCD1234].mkv") == .anime, "anime categorization")
    expect(MediaLibraryService.categorize(path: "/Users/me/TV/Show.S01E02.mkv", fileName: "Show.S01E02.mkv") == .tvShows, "tv categorization")
    expect(MediaLibraryService.categorize(path: "/Users/me/Movies/Dune.2021.mkv", fileName: "Dune.2021.mkv") == .films, "films categorization")
    let (title, year) = MediaLibraryService.parseDisplayTitleAndYear(from: "Spider-Man.Into.the.Spider-Verse.2018.2160p")
    expect(title == "Spider-Man Into the Spider-Verse" && year == "2018", "title/year cleanup")
    print("✓ M3UParser & Categorizer checks completed")
}

// 5. VyroDatabaseTests
do {
    let db = try VyroDatabase(path: ":memory:")
    db.savePlaybackState(PlaybackStateRecord(
        mediaPath: "/Movies/test.mkv",
        mediaTitle: "Test Movie",
        lastPosition: 321.5,
        duration: 1000,
        playbackSpeed: 1.5,
        sid: 2,
        aid: 1
    ))
    let loaded = db.loadPlaybackState(for: "/Movies/test.mkv")
    expect(loaded?.lastPosition == 321.5, "saved position matches")
    expect(loaded?.playbackSpeed == 1.5, "saved speed matches")

    let bm = BookmarkRecord(mediaPath: "/Movies/test.mkv", timestamp: 45, label: "Intro")
    db.saveBookmark(bm)
    expect(db.loadBookmarks(for: "/Movies/test.mkv").count == 1, "bookmark saved")
    db.deleteBookmark(id: bm.id)
    expect(db.loadBookmarks(for: "/Movies/test.mkv").isEmpty, "bookmark deleted")

    let playlist = PlaylistRecord(name: "Favorites")
    db.savePlaylist(playlist)
    db.addPlaylistItem(PlaylistItemRecord(playlistId: playlist.id, filePath: "/a.mkv", fileName: "a.mkv", position: 0))
    expect(db.loadPlaylists().first?.itemCount == 1, "playlist item count == 1")
    db.deletePlaylist(id: playlist.id)
    expect(db.loadPlaylistItems(playlistId: playlist.id).isEmpty, "playlist cascade delete")

    let folder = AllowedFolderRecord(displayName: "Movies", canonicalPath: "/tmp/Movies", bookmarkData: Data([1, 2, 3]))
    db.saveAllowedFolder(folder)
    expect(db.loadAllowedFolders().count == 1, "allowed folder saved")
    db.deleteAllowedFolder(id: folder.id)
    expect(db.loadAllowedFolders().isEmpty, "allowed folder deleted")
    print("✓ VyroDatabase SQLite checks completed")
} catch {
    failed += 1
    print("FAIL VyroDatabase error: \(error)")
}

// 6. FilenameParser checks (including real-world movie & TV examples)
do {
    let spidey = FilenameParser.parse(fileName: "Spider-Man.Into.the.Spider-Verse.2018.720p.BluRay.Hindi.English.DD5.1.x264.ESubs..mkv")
    expect(spidey.kind == .movie, "spider-verse should parse as movie")
    expect(spidey.title == "Spider-Man Into the Spider-Verse", "got movie title: \(spidey.title)")
    expect(spidey.year == 2018, "spider-verse year == 2018")
    expect(spidey.resolution == "720p", "spider-verse resolution == 720p")

    let hp1 = FilenameParser.parse(fileName: "Harry.Potter.and.the.Philosophers.Stone.S01E01.1080p.WEB-DL.Hindi.2.0-English.5.1.ESub.x264-HDHub4u.Ms (1).mkv")
    expect(hp1.kind == .episode, "HP S01E01 should parse as episode")
    expect(hp1.seasonNumber == 1 && hp1.episodeNumber == 1, "HP S01E01 season/ep mismatch")
    expect(hp1.resolution == "1080p", "HP resolution == 1080p")
    expect(hp1.fallbackTitles.contains("Harry Potter"), "HP fallback titles should include 'Harry Potter', got: \(hp1.fallbackTitles)")

    let hp2 = FilenameParser.parse(fileName: "Harry.Potter.and.the.Philosophers.Stone.S01E02.1080p.WEB-DL.mkv")
    expect(hp2.kind == .episode && hp2.seasonNumber == 1 && hp2.episodeNumber == 2, "HP S01E02 mismatch")
    expect(hp1.normalizedShowKey == hp2.normalizedShowKey, "HP episodes share same normalizedShowKey")

    let xEp = FilenameParser.parse(fileName: "Breaking.Bad.2x05.720p.mkv")
    expect(xEp.kind == .episode && xEp.seasonNumber == 2 && xEp.episodeNumber == 5, "2x05 pattern mismatch")

    let anime = FilenameParser.parse(fileName: "[SubsPlease] Frieren - 03 (1080p) [ABCD1234].mkv")
    expect(anime.kind == .episode && anime.title == "Frieren" && anime.episodeNumber == 3, "anime dash pattern mismatch: \(anime)")
    print("✓ FilenameParser checks completed")
}

// 7. Offline Metadata DB & LibraryGrouper checks
do {
    let tmpDB = FileManager.default.temporaryDirectory.appendingPathComponent("vyro_meta_\(UUID().uuidString).sqlite")
    defer {
        try? FileManager.default.removeItem(at: tmpDB)
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmpDB.path + "-wal"))
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmpDB.path + "-shm"))
    }
    let db = try VyroDatabase(path: tmpDB.path)

    let showMeta = MediaMetadataRecord(
        id: "tvmaze:tv:999",
        kind: .tvShow,
        provider: .tvmaze,
        externalID: "999",
        title: "Harry Potter",
        overview: "Ten years after being placed with his relatives...",
        year: 2026,
        genres: ["Fantasy", "Adventure"],
        tmdbRating: 82,
        totalSeasons: 1,
        totalEpisodes: 2
    )
    let ep1Meta = MediaEpisodeRecord(metadataID: showMeta.id, seasonNumber: 1, episodeNumber: 1, title: "The Boy Who Lived", runtimeMinutes: 62)
    let ep2Meta = MediaEpisodeRecord(metadataID: showMeta.id, seasonNumber: 1, episodeNumber: 2, title: "The Sorting Hat", runtimeMinutes: 58)
    let cast1 = MediaCastRecord(metadataID: showMeta.id, name: "Dominic McLaughlin", role: "Harry Potter", isCrew: false, sortOrder: 0)
    db.saveMediaMetadata(showMeta, episodes: [ep1Meta, ep2Meta], cast: [cast1])

    let link1 = MediaMetadataLink(mediaPath: "/Downloads/hp_s01e01.mkv", metadataID: showMeta.id, seasonNumber: 1, episodeNumber: 1)
    let link2 = MediaMetadataLink(mediaPath: "/Downloads/hp_s01e02.mkv", metadataID: showMeta.id, seasonNumber: 1, episodeNumber: 2)
    db.saveMediaMetadataLink(link2)
    db.saveMediaMetadataLink(link1)

    let bundle = db.loadResolvedBundle(for: "/Downloads/hp_s01e01.mkv")
    expect(bundle?.metadata.title == "Harry Potter", "bundle metadata title")
    expect(bundle?.episodes.count == 2, "bundle episodes count")
    expect(bundle?.cast.first?.name == "Dominic McLaughlin", "bundle cast loaded")
    expect(db.countMatchedMetadata() == 1, "matched count == 1")

    db.setFavourite(itemKey: "series:\(showMeta.id)", isFavourite: true)
    expect(db.loadFavouriteKeys().contains("series:\(showMeta.id)"), "favourite saved")
    db.setFavourite(itemKey: "series:\(showMeta.id)", isFavourite: false)
    expect(!db.loadFavouriteKeys().contains("series:\(showMeta.id)"), "favourite removed")

    // Verify grouping merges both episodes under ONE series entry sorted S1E1 -> S1E2!
    let item2 = MediaItem(
        url: URL(fileURLWithPath: "/Downloads/hp_s01e02.mkv"),
        path: "/Downloads/hp_s01e02.mkv",
        fileName: "hp_s01e02.mkv",
        title: "Harry Potter",
        folderPath: "/Downloads",
        fileSize: 1000,
        dateModified: Date(),
        category: .tvShows,
        seasonNumber: 1,
        episodeNumber: 2,
        showKey: "harry-potter"
    )
    let item1 = MediaItem(
        url: URL(fileURLWithPath: "/Downloads/hp_s01e01.mkv"),
        path: "/Downloads/hp_s01e01.mkv",
        fileName: "hp_s01e01.mkv",
        title: "Harry Potter",
        folderPath: "/Downloads",
        fileSize: 1000,
        dateModified: Date(),
        category: .tvShows,
        seasonNumber: 1,
        episodeNumber: 1,
        showKey: "harry-potter"
    )
    let movie = MediaItem(
        url: URL(fileURLWithPath: "/Downloads/spider.mkv"),
        path: "/Downloads/spider.mkv",
        fileName: "spider.mkv",
        title: "Spider-Man: Into the Spider-Verse",
        year: "2018",
        folderPath: "/Downloads",
        fileSize: 2000,
        dateModified: Date(),
        category: .films
    )

    let grouped = LibraryGrouper.group(
        items: [item2, movie, item1],
        links: db.loadAllMetadataLinks(),
        metadataByID: db.loadAllMediaMetadata(),
        episodesByMetadataID: [showMeta.id: db.loadEpisodes(for: showMeta.id)],
        sort: .titleAsc
    )
    expect(grouped.count == 2, "expected 2 grouped entries (1 series + 1 movie), got \(grouped.count)")
    if case .series(_, let title, _, let eps) = grouped.first {
        expect(title == "Harry Potter", "grouped series title == Harry Potter")
        expect(eps.count == 2, "series holds both episodes")
        expect(eps[0].episodeNumber == 1 && eps[0].displayTitle == "The Boy Who Lived", "ep1 ordered first with metadata name")
        expect(eps[1].episodeNumber == 2 && eps[1].displayTitle == "The Sorting Hat", "ep2 ordered second with metadata name")
    } else {
        expect(false, "first grouped entry should be Harry Potter series")
    }
    print("✓ Offline Metadata DB & LibraryGrouper checks completed")
} catch {
    failed += 1
    print("FAIL Metadata DB / Grouper error: \(error)")
}

print("\nRESULT: \(passed) passed, \(failed) failed")
if failed > 0 {
    exit(1)
}
