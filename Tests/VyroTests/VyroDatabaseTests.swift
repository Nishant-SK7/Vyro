import VyroPersistence
import VyroPermissions
import Foundation
import XCTest

final class VyroDatabaseTests: XCTestCase {
    func testPlaybackStateAndBookmarksCRUD() throws {
        let db = try VyroDatabase(path: ":memory:")
        let state = PlaybackStateRecord(
            mediaPath: "/Movies/test.mkv",
            mediaTitle: "Test Movie",
            lastPosition: 321.5,
            duration: 1000,
            playbackSpeed: 1.5,
            sid: 2,
            aid: 1
        )
        db.savePlaybackState(state)
        let loaded = db.loadPlaybackState(for: "/Movies/test.mkv")
        XCTAssertEqual(loaded?.lastPosition, 321.5)
        XCTAssertEqual(loaded?.playbackSpeed, 1.5)
        XCTAssertEqual(loaded?.progress ?? 0, 0.3215, accuracy: 0.001)

        let bm = BookmarkRecord(mediaPath: "/Movies/test.mkv", timestamp: 45, label: "Intro")
        db.saveBookmark(bm)
        XCTAssertEqual(db.loadBookmarks(for: "/Movies/test.mkv").count, 1)
        db.deleteBookmark(id: bm.id)
        XCTAssertEqual(db.loadBookmarks(for: "/Movies/test.mkv").count, 0)
    }

    func testPlaylistCascadeAndAllowedFolders() throws {
        let db = try VyroDatabase(path: ":memory:")
        let playlist = PlaylistRecord(name: "Favorites")
        db.savePlaylist(playlist)
        db.addPlaylistItem(PlaylistItemRecord(playlistId: playlist.id, filePath: "/a.mkv", fileName: "a.mkv", position: 0))
        XCTAssertEqual(db.loadPlaylists().first?.itemCount, 1)
        db.deletePlaylist(id: playlist.id)
        XCTAssertEqual(db.loadPlaylistItems(playlistId: playlist.id).count, 0)

        let folder = AllowedFolderRecord(displayName: "Movies", canonicalPath: "/tmp/Movies", bookmarkData: Data([1, 2, 3]))
        db.saveAllowedFolder(folder)
        XCTAssertEqual(db.loadAllowedFolders().count, 1)
        db.deleteAllowedFolder(id: folder.id)
        XCTAssertEqual(db.loadAllowedFolders().count, 0)
    }
}
