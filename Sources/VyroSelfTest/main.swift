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

print("\nRESULT: \(passed) passed, \(failed) failed")
if failed > 0 {
    exit(1)
}
