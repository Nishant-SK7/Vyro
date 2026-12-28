import VyroPermissions
import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct PlaybackStateRecord: Identifiable, Equatable, Codable {
    public var id: String { mediaPath }
    public var mediaPath: String
    public var mediaTitle: String
    public var lastPosition: Double
    public var duration: Double
    public var playbackSpeed: Double
    public var videoZoom: Double
    public var sid: Int
    public var secondarySid: Int
    public var subDelay: Double
    public var subSpeed: Double
    public var aid: Int
    public var audioDelay: Double
    public var externalSubtitles: String
    public var hasBeenWatched: Bool
    public var updatedAt: Date

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(lastPosition / duration, 0), 1)
    }

    public init(
        mediaPath: String,
        mediaTitle: String,
        lastPosition: Double = 0,
        duration: Double = 0,
        playbackSpeed: Double = 1.0,
        videoZoom: Double = 0,
        sid: Int = -1,
        secondarySid: Int = -1,
        subDelay: Double = 0,
        subSpeed: Double = 1.0,
        aid: Int = -1,
        audioDelay: Double = 0,
        externalSubtitles: String = "",
        hasBeenWatched: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.mediaPath = mediaPath
        self.mediaTitle = mediaTitle
        self.lastPosition = lastPosition
        self.duration = duration
        self.playbackSpeed = playbackSpeed
        self.videoZoom = videoZoom
        self.sid = sid
        self.secondarySid = secondarySid
        self.subDelay = subDelay
        self.subSpeed = subSpeed
        self.aid = aid
        self.audioDelay = audioDelay
        self.externalSubtitles = externalSubtitles
        self.hasBeenWatched = hasBeenWatched
        self.updatedAt = updatedAt
    }
}

public struct PlaylistRecord: Identifiable, Equatable, Codable {
    public let id: String
    public var name: String
    public var m3uSourceURL: String?
    public var isM3U: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var itemCount: Int

    public init(
        id: String = UUID().uuidString,
        name: String,
        m3uSourceURL: String? = nil,
        isM3U: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        itemCount: Int = 0
    ) {
        self.id = id
        self.name = name
        self.m3uSourceURL = m3uSourceURL
        self.isM3U = isM3U
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.itemCount = itemCount
    }
}

public struct PlaylistItemRecord: Identifiable, Equatable, Codable {
    public let id: String
    public var playlistId: String
    public var filePath: String
    public var fileName: String
    public var position: Int
    public var addedAt: Date

    public init(
        id: String = UUID().uuidString,
        playlistId: String,
        filePath: String,
        fileName: String,
        position: Int,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.playlistId = playlistId
        self.filePath = filePath
        self.fileName = fileName
        self.position = position
        self.addedAt = addedAt
    }
}

public struct BookmarkRecord: Identifiable, Equatable, Codable {
    public let id: String
    public var mediaPath: String
    public var timestamp: Double
    public var label: String
    public var notes: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        mediaPath: String,
        timestamp: Double,
        label: String,
        notes: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.mediaPath = mediaPath
        self.timestamp = timestamp
        self.label = label
        self.notes = notes
        self.createdAt = createdAt
    }
}

public struct NetworkConnectionRecord: Identifiable, Equatable, Codable {
    public enum ProtocolType: String, CaseIterable, Codable, Identifiable {
        case smb = "SMB"
        case ftp = "FTP"
        case webdav = "WebDAV"
        case sftp = "SFTP"
        public var id: String { rawValue }
    }

    public let id: String
    public var name: String
    public var protocolType: ProtocolType
    public var host: String
    public var port: Int
    public var username: String
    public var path: String
    public var useHTTPS: Bool
    public var isAnonymous: Bool
    public var lastConnectedAt: Date?

    public init(
        id: String = UUID().uuidString,
        name: String,
        protocolType: ProtocolType,
        host: String,
        port: Int,
        username: String = "",
        path: String = "/",
        useHTTPS: Bool = false,
        isAnonymous: Bool = false,
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.protocolType = protocolType
        self.host = host
        self.port = port
        self.username = username
        self.path = path
        self.useHTTPS = useHTTPS
        self.isAnonymous = isAnonymous
        self.lastConnectedAt = lastConnectedAt
    }
}

/// Thread-safe SQLite3 WAL database matching mpvEx's persistence model plus
/// Vyro's allowed-folder security bookmarks and VLC-style bookmarks.
public final class VyroDatabase: AllowedFolderStore {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    public static func defaultDatabaseURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Vyro", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let vyroDB = dir.appendingPathComponent("vyro.sqlite")
        // One-time seamless migration from legacy Fliq database if present.
        let legacyDB = appSupport.appendingPathComponent("Fliq/fliq.sqlite")
        if !FileManager.default.fileExists(atPath: vyroDB.path),
           FileManager.default.fileExists(atPath: legacyDB.path) {
            try? FileManager.default.copyItem(at: legacyDB, to: vyroDB)
        }
        return vyroDB
    }

    public init(path: String? = nil) throws {
        let resolvedPath = path ?? Self.defaultDatabaseURL().path
        var handle: OpaquePointer?
        guard sqlite3_open_v2(
            resolvedPath,
            &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil
        ) == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite open error"
            sqlite3_close(handle)
            throw NSError(domain: "VyroDatabase", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        self.db = handle
        exec("PRAGMA journal_mode = WAL;")
        exec("PRAGMA foreign_keys = ON;")
        exec("PRAGMA busy_timeout = 5000;")
        migrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func migrate() {
        exec("""
        CREATE TABLE IF NOT EXISTS allowed_folders (
            id TEXT PRIMARY KEY,
            display_name TEXT NOT NULL,
            canonical_path TEXT NOT NULL UNIQUE,
            bookmark_data BLOB NOT NULL,
            added_at REAL NOT NULL,
            last_verified_at REAL NOT NULL,
            is_available INTEGER NOT NULL DEFAULT 1,
            needs_reauth INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS playback_state (
            media_path TEXT PRIMARY KEY,
            media_title TEXT NOT NULL,
            last_position REAL NOT NULL DEFAULT 0,
            duration REAL NOT NULL DEFAULT 0,
            playback_speed REAL NOT NULL DEFAULT 1.0,
            video_zoom REAL NOT NULL DEFAULT 0.0,
            sid INTEGER NOT NULL DEFAULT -1,
            secondary_sid INTEGER NOT NULL DEFAULT -1,
            sub_delay REAL NOT NULL DEFAULT 0,
            sub_speed REAL NOT NULL DEFAULT 1.0,
            aid INTEGER NOT NULL DEFAULT -1,
            audio_delay REAL NOT NULL DEFAULT 0,
            external_subtitles TEXT NOT NULL DEFAULT '',
            has_been_watched INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            m3u_source_url TEXT,
            is_m3u INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS playlist_items (
            id TEXT PRIMARY KEY,
            playlist_id TEXT NOT NULL,
            file_path TEXT NOT NULL,
            file_name TEXT NOT NULL,
            position INTEGER NOT NULL,
            added_at REAL NOT NULL,
            FOREIGN KEY(playlist_id) REFERENCES playlists(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_playlist_items_playlist_id ON playlist_items(playlist_id);
        CREATE TABLE IF NOT EXISTS bookmarks (
            id TEXT PRIMARY KEY,
            media_path TEXT NOT NULL,
            timestamp REAL NOT NULL,
            label TEXT NOT NULL,
            notes TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_bookmarks_media_path ON bookmarks(media_path);
        CREATE TABLE IF NOT EXISTS network_connections (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            protocol TEXT NOT NULL,
            host TEXT NOT NULL,
            port INTEGER NOT NULL,
            username TEXT NOT NULL DEFAULT '',
            path TEXT NOT NULL DEFAULT '/',
            use_https INTEGER NOT NULL DEFAULT 0,
            is_anonymous INTEGER NOT NULL DEFAULT 0,
            last_connected_at REAL
        );
        CREATE TABLE IF NOT EXISTS media_metadata (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            provider TEXT NOT NULL,
            external_id TEXT NOT NULL,
            status TEXT NOT NULL,
            title TEXT NOT NULL,
            original_title TEXT NOT NULL DEFAULT '',
            tagline TEXT NOT NULL DEFAULT '',
            overview TEXT NOT NULL DEFAULT '',
            year INTEGER,
            release_date TEXT,
            runtime_minutes INTEGER,
            certification TEXT,
            genres TEXT NOT NULL DEFAULT '',
            tmdb_rating INTEGER,
            imdb_rating REAL,
            rotten_tomatoes_rating INTEGER,
            audience_rating INTEGER,
            poster_local_path TEXT,
            backdrop_local_path TEXT,
            logo_local_path TEXT,
            total_seasons INTEGER,
            total_episodes INTEGER,
            fetched_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS media_metadata_links (
            media_path TEXT PRIMARY KEY,
            metadata_id TEXT NOT NULL,
            season_number INTEGER,
            episode_number INTEGER,
            updated_at REAL NOT NULL,
            FOREIGN KEY(metadata_id) REFERENCES media_metadata(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_metadata_links_id ON media_metadata_links(metadata_id);
        CREATE TABLE IF NOT EXISTS media_episodes (
            metadata_id TEXT NOT NULL,
            season_number INTEGER NOT NULL,
            episode_number INTEGER NOT NULL,
            title TEXT NOT NULL,
            overview TEXT NOT NULL DEFAULT '',
            air_date TEXT,
            runtime_minutes INTEGER,
            rating REAL,
            still_local_path TEXT,
            PRIMARY KEY(metadata_id, season_number, episode_number),
            FOREIGN KEY(metadata_id) REFERENCES media_metadata(id) ON DELETE CASCADE
        );
        CREATE TABLE IF NOT EXISTS media_cast (
            metadata_id TEXT NOT NULL,
            sort_order INTEGER NOT NULL,
            is_crew INTEGER NOT NULL DEFAULT 0,
            name TEXT NOT NULL,
            role TEXT NOT NULL DEFAULT '',
            profile_local_path TEXT,
            PRIMARY KEY(metadata_id, is_crew, sort_order),
            FOREIGN KEY(metadata_id) REFERENCES media_metadata(id) ON DELETE CASCADE
        );
        CREATE TABLE IF NOT EXISTS media_favourites (
            item_key TEXT PRIMARY KEY,
            created_at REAL NOT NULL
        );
        """)
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    // MARK: - AllowedFolderStore

    public func loadAllowedFolders() -> [AllowedFolderRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT id, display_name, canonical_path, bookmark_data, added_at, last_verified_at, is_available, needs_reauth FROM allowed_folders ORDER BY added_at ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        var results: [AllowedFolderRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let blobPtr = sqlite3_column_blob(stmt, 3)
            let blobLen = Int(sqlite3_column_bytes(stmt, 3))
            let data = blobPtr.map { Data(bytes: $0, count: blobLen) } ?? Data()
            results.append(
                AllowedFolderRecord(
                    id: columnText(stmt, 0),
                    displayName: columnText(stmt, 1),
                    canonicalPath: columnText(stmt, 2),
                    bookmarkData: data,
                    addedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                    lastVerifiedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                    isAvailable: sqlite3_column_int(stmt, 6) != 0,
                    needsReauthorization: sqlite3_column_int(stmt, 7) != 0
                )
            )
        }
        return results
    }

    public func saveAllowedFolder(_ record: AllowedFolderRecord) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = """
        INSERT INTO allowed_folders (id, display_name, canonical_path, bookmark_data, added_at, last_verified_at, is_available, needs_reauth)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            display_name = excluded.display_name,
            canonical_path = excluded.canonical_path,
            bookmark_data = excluded.bookmark_data,
            last_verified_at = excluded.last_verified_at,
            is_available = excluded.is_available,
            needs_reauth = excluded.needs_reauth;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, record.id)
        bindText(stmt, 2, record.displayName)
        bindText(stmt, 3, record.canonicalPath)
        _ = record.bookmarkData.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, 4, raw.baseAddress, Int32(raw.count), SQLITE_TRANSIENT)
        }
        sqlite3_bind_double(stmt, 5, record.addedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 6, record.lastVerifiedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 7, record.isAvailable ? 1 : 0)
        sqlite3_bind_int(stmt, 8, record.needsReauthorization ? 1 : 0)
        sqlite3_step(stmt)
    }

    public func deleteAllowedFolder(id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM allowed_folders WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        sqlite3_step(stmt)
    }

    // MARK: - Playback State

    public func savePlaybackState(_ state: PlaybackStateRecord) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = """
        INSERT INTO playback_state (
            media_path, media_title, last_position, duration, playback_speed, video_zoom,
            sid, secondary_sid, sub_delay, sub_speed, aid, audio_delay, external_subtitles,
            has_been_watched, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(media_path) DO UPDATE SET
            media_title = excluded.media_title,
            last_position = excluded.last_position,
            duration = excluded.duration,
            playback_speed = excluded.playback_speed,
            video_zoom = excluded.video_zoom,
            sid = excluded.sid,
            secondary_sid = excluded.secondary_sid,
            sub_delay = excluded.sub_delay,
            sub_speed = excluded.sub_speed,
            aid = excluded.aid,
            audio_delay = excluded.audio_delay,
            external_subtitles = excluded.external_subtitles,
            has_been_watched = excluded.has_been_watched,
            updated_at = excluded.updated_at;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, state.mediaPath)
        bindText(stmt, 2, state.mediaTitle)
        sqlite3_bind_double(stmt, 3, state.lastPosition)
        sqlite3_bind_double(stmt, 4, state.duration)
        sqlite3_bind_double(stmt, 5, state.playbackSpeed)
        sqlite3_bind_double(stmt, 6, state.videoZoom)
        sqlite3_bind_int(stmt, 7, Int32(state.sid))
        sqlite3_bind_int(stmt, 8, Int32(state.secondarySid))
        sqlite3_bind_double(stmt, 9, state.subDelay)
        sqlite3_bind_double(stmt, 10, state.subSpeed)
        sqlite3_bind_int(stmt, 11, Int32(state.aid))
        sqlite3_bind_double(stmt, 12, state.audioDelay)
        bindText(stmt, 13, state.externalSubtitles)
        sqlite3_bind_int(stmt, 14, state.hasBeenWatched ? 1 : 0)
        sqlite3_bind_double(stmt, 15, state.updatedAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func loadPlaybackState(for mediaPath: String) -> PlaybackStateRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        let sql = "SELECT media_path, media_title, last_position, duration, playback_speed, video_zoom, sid, secondary_sid, sub_delay, sub_speed, aid, audio_delay, external_subtitles, has_been_watched, updated_at FROM playback_state WHERE media_path = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaPath)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readPlaybackStateRow(stmt)
    }

    public func loadRecentPlaybackStates(limit: Int = 24) -> [PlaybackStateRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT media_path, media_title, last_position, duration, playback_speed, video_zoom, sid, secondary_sid, sub_delay, sub_speed, aid, audio_delay, external_subtitles, has_been_watched, updated_at FROM playback_state ORDER BY updated_at DESC LIMIT ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        var rows: [PlaybackStateRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readPlaybackStateRow(stmt))
        }
        return rows
    }

    public func deletePlaybackState(for mediaPath: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM playback_state WHERE media_path = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaPath)
        sqlite3_step(stmt)
    }

    private func readPlaybackStateRow(_ stmt: OpaquePointer?) -> PlaybackStateRecord {
        PlaybackStateRecord(
            mediaPath: columnText(stmt, 0),
            mediaTitle: columnText(stmt, 1),
            lastPosition: sqlite3_column_double(stmt, 2),
            duration: sqlite3_column_double(stmt, 3),
            playbackSpeed: sqlite3_column_double(stmt, 4),
            videoZoom: sqlite3_column_double(stmt, 5),
            sid: Int(sqlite3_column_int(stmt, 6)),
            secondarySid: Int(sqlite3_column_int(stmt, 7)),
            subDelay: sqlite3_column_double(stmt, 8),
            subSpeed: sqlite3_column_double(stmt, 9),
            aid: Int(sqlite3_column_int(stmt, 10)),
            audioDelay: sqlite3_column_double(stmt, 11),
            externalSubtitles: columnText(stmt, 12),
            hasBeenWatched: sqlite3_column_int(stmt, 13) != 0,
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))
        )
    }

    // MARK: - Playlists

    public func loadPlaylists() -> [PlaylistRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = """
        SELECT p.id, p.name, p.m3u_source_url, p.is_m3u, p.created_at, p.updated_at,
               (SELECT COUNT(*) FROM playlist_items i WHERE i.playlist_id = p.id)
        FROM playlists p ORDER BY p.updated_at DESC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [PlaylistRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let source = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : columnText(stmt, 2)
            out.append(
                PlaylistRecord(
                    id: columnText(stmt, 0),
                    name: columnText(stmt, 1),
                    m3uSourceURL: source,
                    isM3U: sqlite3_column_int(stmt, 3) != 0,
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                    itemCount: Int(sqlite3_column_int(stmt, 6))
                )
            )
        }
        return out
    }

    public func savePlaylist(_ playlist: PlaylistRecord) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = """
        INSERT INTO playlists (id, name, m3u_source_url, is_m3u, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            m3u_source_url = excluded.m3u_source_url,
            is_m3u = excluded.is_m3u,
            updated_at = excluded.updated_at;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, playlist.id)
        bindText(stmt, 2, playlist.name)
        if let source = playlist.m3uSourceURL {
            bindText(stmt, 3, source)
        } else {
            sqlite3_bind_null(stmt, 3)
        }
        sqlite3_bind_int(stmt, 4, playlist.isM3U ? 1 : 0)
        sqlite3_bind_double(stmt, 5, playlist.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 6, playlist.updatedAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func deletePlaylist(id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM playlists WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        sqlite3_step(stmt)
    }

    public func addPlaylistItem(_ item: PlaylistItemRecord) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = "INSERT OR REPLACE INTO playlist_items (id, playlist_id, file_path, file_name, position, added_at) VALUES (?, ?, ?, ?, ?, ?);"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, item.id)
        bindText(stmt, 2, item.playlistId)
        bindText(stmt, 3, item.filePath)
        bindText(stmt, 4, item.fileName)
        sqlite3_bind_int(stmt, 5, Int32(item.position))
        sqlite3_bind_double(stmt, 6, item.addedAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func loadPlaylistItems(playlistId: String) -> [PlaylistItemRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT id, playlist_id, file_path, file_name, position, added_at FROM playlist_items WHERE playlist_id = ? ORDER BY position ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, playlistId)
        var out: [PlaylistItemRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(
                PlaylistItemRecord(
                    id: columnText(stmt, 0),
                    playlistId: columnText(stmt, 1),
                    filePath: columnText(stmt, 2),
                    fileName: columnText(stmt, 3),
                    position: Int(sqlite3_column_int(stmt, 4)),
                    addedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                )
            )
        }
        return out
    }

    // MARK: - Bookmarks

    public func loadBookmarks(for mediaPath: String) -> [BookmarkRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT id, media_path, timestamp, label, notes, created_at FROM bookmarks WHERE media_path = ? ORDER BY timestamp ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaPath)
        var out: [BookmarkRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(
                BookmarkRecord(
                    id: columnText(stmt, 0),
                    mediaPath: columnText(stmt, 1),
                    timestamp: sqlite3_column_double(stmt, 2),
                    label: columnText(stmt, 3),
                    notes: columnText(stmt, 4),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                )
            )
        }
        return out
    }

    public func saveBookmark(_ bookmark: BookmarkRecord) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = "INSERT OR REPLACE INTO bookmarks (id, media_path, timestamp, label, notes, created_at) VALUES (?, ?, ?, ?, ?, ?);"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, bookmark.id)
        bindText(stmt, 2, bookmark.mediaPath)
        sqlite3_bind_double(stmt, 3, bookmark.timestamp)
        bindText(stmt, 4, bookmark.label)
        bindText(stmt, 5, bookmark.notes)
        sqlite3_bind_double(stmt, 6, bookmark.createdAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func deleteBookmark(id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM bookmarks WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        sqlite3_step(stmt)
    }

    // MARK: - Network Connections (metadata only; secrets stored in Keychain)

    public func loadNetworkConnections() -> [NetworkConnectionRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = "SELECT id, name, protocol, host, port, username, path, use_https, is_anonymous, last_connected_at FROM network_connections ORDER BY name ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [NetworkConnectionRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let last = sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
            out.append(
                NetworkConnectionRecord(
                    id: columnText(stmt, 0),
                    name: columnText(stmt, 1),
                    protocolType: NetworkConnectionRecord.ProtocolType(rawValue: columnText(stmt, 2)) ?? .smb,
                    host: columnText(stmt, 3),
                    port: Int(sqlite3_column_int(stmt, 4)),
                    username: columnText(stmt, 5),
                    path: columnText(stmt, 6),
                    useHTTPS: sqlite3_column_int(stmt, 7) != 0,
                    isAnonymous: sqlite3_column_int(stmt, 8) != 0,
                    lastConnectedAt: last
                )
            )
        }
        return out
    }

    public func saveNetworkConnection(_ conn: NetworkConnectionRecord) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = """
        INSERT OR REPLACE INTO network_connections (
            id, name, protocol, host, port, username, path, use_https, is_anonymous, last_connected_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, conn.id)
        bindText(stmt, 2, conn.name)
        bindText(stmt, 3, conn.protocolType.rawValue)
        bindText(stmt, 4, conn.host)
        sqlite3_bind_int(stmt, 5, Int32(conn.port))
        bindText(stmt, 6, conn.username)
        bindText(stmt, 7, conn.path)
        sqlite3_bind_int(stmt, 8, conn.useHTTPS ? 1 : 0)
        sqlite3_bind_int(stmt, 9, conn.isAnonymous ? 1 : 0)
        if let last = conn.lastConnectedAt {
            sqlite3_bind_double(stmt, 10, last.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 10)
        }
        sqlite3_step(stmt)
    }

    public func deleteNetworkConnection(id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM network_connections WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        sqlite3_step(stmt)
    }

    // MARK: - Offline Metadata Cache & Series Links

    private func bindOptionalText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value {
            bindText(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer?, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int(stmt, index, Int32(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer?, _ index: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnOptionalText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : columnText(stmt, index)
    }

    private func columnOptionalInt(_ stmt: OpaquePointer?, _ index: Int32) -> Int? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, index))
    }

    private func columnOptionalDouble(_ stmt: OpaquePointer?, _ index: Int32) -> Double? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, index)
    }

    public func saveMediaMetadata(
        _ record: MediaMetadataRecord,
        episodes: [MediaEpisodeRecord] = [],
        cast: [MediaCastRecord] = []
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        exec("BEGIN IMMEDIATE TRANSACTION;")
        defer { exec("COMMIT;") }

        var stmt: OpaquePointer?
        let sql = """
        INSERT OR REPLACE INTO media_metadata (
            id, kind, provider, external_id, status, title, original_title, tagline, overview,
            year, release_date, runtime_minutes, certification, genres,
            tmdb_rating, imdb_rating, rotten_tomatoes_rating, audience_rating,
            poster_local_path, backdrop_local_path, logo_local_path,
            total_seasons, total_episodes, fetched_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, record.id)
            bindText(stmt, 2, record.kind.rawValue)
            bindText(stmt, 3, record.provider.rawValue)
            bindText(stmt, 4, record.externalID)
            bindText(stmt, 5, record.status.rawValue)
            bindText(stmt, 6, record.title)
            bindText(stmt, 7, record.originalTitle)
            bindText(stmt, 8, record.tagline)
            bindText(stmt, 9, record.overview)
            bindOptionalInt(stmt, 10, record.year)
            bindOptionalText(stmt, 11, record.releaseDate)
            bindOptionalInt(stmt, 12, record.runtimeMinutes)
            bindOptionalText(stmt, 13, record.certification)
            let genresJSON = (try? String(data: JSONEncoder().encode(record.genres), encoding: .utf8)) ?? "[]"
            bindText(stmt, 14, genresJSON)
            bindOptionalInt(stmt, 15, record.tmdbRating)
            bindOptionalDouble(stmt, 16, record.imdbRating)
            bindOptionalInt(stmt, 17, record.rottenTomatoesRating)
            bindOptionalInt(stmt, 18, record.audienceRating)
            bindOptionalText(stmt, 19, record.posterLocalPath)
            bindOptionalText(stmt, 20, record.backdropLocalPath)
            bindOptionalText(stmt, 21, record.logoLocalPath)
            bindOptionalInt(stmt, 22, record.totalSeasons)
            bindOptionalInt(stmt, 23, record.totalEpisodes)
            sqlite3_bind_double(stmt, 24, record.fetchedAt.timeIntervalSince1970)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }

        if !episodes.isEmpty {
            var epStmt: OpaquePointer?
            let epSQL = """
            INSERT OR REPLACE INTO media_episodes (
                metadata_id, season_number, episode_number, title, overview,
                air_date, runtime_minutes, rating, still_local_path
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            if sqlite3_prepare_v2(db, epSQL, -1, &epStmt, nil) == SQLITE_OK {
                for ep in episodes {
                    sqlite3_reset(epStmt)
                    sqlite3_clear_bindings(epStmt)
                    bindText(epStmt, 1, record.id)
                    sqlite3_bind_int(epStmt, 2, Int32(ep.seasonNumber))
                    sqlite3_bind_int(epStmt, 3, Int32(ep.episodeNumber))
                    bindText(epStmt, 4, ep.title)
                    bindText(epStmt, 5, ep.overview)
                    bindOptionalText(epStmt, 6, ep.airDate)
                    bindOptionalInt(epStmt, 7, ep.runtimeMinutes)
                    bindOptionalDouble(epStmt, 8, ep.rating)
                    bindOptionalText(epStmt, 9, ep.stillLocalPath)
                    sqlite3_step(epStmt)
                }
                sqlite3_finalize(epStmt)
            }
        }

        if !cast.isEmpty {
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM media_cast WHERE metadata_id = ?;", -1, &delStmt, nil) == SQLITE_OK {
                bindText(delStmt, 1, record.id)
                sqlite3_step(delStmt)
                sqlite3_finalize(delStmt)
            }
            var castStmt: OpaquePointer?
            let castSQL = """
            INSERT OR REPLACE INTO media_cast (
                metadata_id, sort_order, is_crew, name, role, profile_local_path
            ) VALUES (?, ?, ?, ?, ?, ?);
            """
            if sqlite3_prepare_v2(db, castSQL, -1, &castStmt, nil) == SQLITE_OK {
                for person in cast {
                    sqlite3_reset(castStmt)
                    sqlite3_clear_bindings(castStmt)
                    bindText(castStmt, 1, record.id)
                    sqlite3_bind_int(castStmt, 2, Int32(person.sortOrder))
                    sqlite3_bind_int(castStmt, 3, person.isCrew ? 1 : 0)
                    bindText(castStmt, 4, person.name)
                    bindText(castStmt, 5, person.role)
                    bindOptionalText(castStmt, 6, person.profileLocalPath)
                    sqlite3_step(castStmt)
                }
                sqlite3_finalize(castStmt)
            }
        }
    }

    public func saveMediaMetadataLink(_ link: MediaMetadataLink) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = """
        INSERT OR REPLACE INTO media_metadata_links (
            media_path, metadata_id, season_number, episode_number, updated_at
        ) VALUES (?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, link.mediaPath)
        bindText(stmt, 2, link.metadataID)
        bindOptionalInt(stmt, 3, link.seasonNumber)
        bindOptionalInt(stmt, 4, link.episodeNumber)
        sqlite3_bind_double(stmt, 5, link.updatedAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func loadMediaMetadata(id: String) -> MediaMetadataRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        let sql = """
        SELECT id, kind, provider, external_id, status, title, original_title, tagline, overview,
               year, release_date, runtime_minutes, certification, genres,
               tmdb_rating, imdb_rating, rotten_tomatoes_rating, audience_rating,
               poster_local_path, backdrop_local_path, logo_local_path,
               total_seasons, total_episodes, fetched_at
        FROM media_metadata WHERE id = ? LIMIT 1;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readMetadataRow(stmt)
    }

    public func loadAllMetadataLinks() -> [String: MediaMetadataLink] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [:] }
        var stmt: OpaquePointer?
        let sql = "SELECT media_path, metadata_id, season_number, episode_number, updated_at FROM media_metadata_links;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var out: [String: MediaMetadataLink] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let link = MediaMetadataLink(
                mediaPath: columnText(stmt, 0),
                metadataID: columnText(stmt, 1),
                seasonNumber: columnOptionalInt(stmt, 2),
                episodeNumber: columnOptionalInt(stmt, 3),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            )
            out[link.mediaPath] = link
        }
        return out
    }

    public func loadAllMediaMetadata() -> [String: MediaMetadataRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [:] }
        var stmt: OpaquePointer?
        let sql = """
        SELECT id, kind, provider, external_id, status, title, original_title, tagline, overview,
               year, release_date, runtime_minutes, certification, genres,
               tmdb_rating, imdb_rating, rotten_tomatoes_rating, audience_rating,
               poster_local_path, backdrop_local_path, logo_local_path,
               total_seasons, total_episodes, fetched_at
        FROM media_metadata;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var out: [String: MediaMetadataRecord] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let rec = readMetadataRow(stmt)
            out[rec.id] = rec
        }
        return out
    }

    public func loadEpisodes(for metadataID: String) -> [MediaEpisodeRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = """
        SELECT metadata_id, season_number, episode_number, title, overview,
               air_date, runtime_minutes, rating, still_local_path
        FROM media_episodes WHERE metadata_id = ?
        ORDER BY season_number ASC, episode_number ASC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, metadataID)
        var out: [MediaEpisodeRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(
                MediaEpisodeRecord(
                    metadataID: columnText(stmt, 0),
                    seasonNumber: Int(sqlite3_column_int(stmt, 1)),
                    episodeNumber: Int(sqlite3_column_int(stmt, 2)),
                    title: columnText(stmt, 3),
                    overview: columnText(stmt, 4),
                    airDate: columnOptionalText(stmt, 5),
                    runtimeMinutes: columnOptionalInt(stmt, 6),
                    rating: columnOptionalDouble(stmt, 7),
                    stillLocalPath: columnOptionalText(stmt, 8)
                )
            )
        }
        return out
    }

    public func loadCast(for metadataID: String) -> [MediaCastRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = """
        SELECT metadata_id, sort_order, is_crew, name, role, profile_local_path
        FROM media_cast WHERE metadata_id = ?
        ORDER BY is_crew DESC, sort_order ASC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, metadataID)
        var out: [MediaCastRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(
                MediaCastRecord(
                    metadataID: columnText(stmt, 0),
                    name: columnText(stmt, 3),
                    role: columnText(stmt, 4),
                    isCrew: sqlite3_column_int(stmt, 2) != 0,
                    profileLocalPath: columnOptionalText(stmt, 5),
                    sortOrder: Int(sqlite3_column_int(stmt, 1))
                )
            )
        }
        return out
    }

    public func loadResolvedBundle(for mediaPath: String) -> ResolvedMediaBundle? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        let sql = "SELECT media_path, metadata_id, season_number, episode_number, updated_at FROM media_metadata_links WHERE media_path = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaPath)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let link = MediaMetadataLink(
            mediaPath: columnText(stmt, 0),
            metadataID: columnText(stmt, 1),
            seasonNumber: columnOptionalInt(stmt, 2),
            episodeNumber: columnOptionalInt(stmt, 3),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
        )
        guard let metadata = loadMediaMetadata(id: link.metadataID) else { return nil }
        return ResolvedMediaBundle(
            metadata: metadata,
            link: link,
            episodes: loadEpisodes(for: metadata.id),
            cast: loadCast(for: metadata.id)
        )
    }

    public func deleteMetadataLink(for mediaPath: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM media_metadata_links WHERE media_path = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaPath)
        sqlite3_step(stmt)
    }

    public func clearAllMetadata() {
        lock.lock()
        defer { lock.unlock() }
        exec("DELETE FROM media_metadata_links; DELETE FROM media_episodes; DELETE FROM media_cast; DELETE FROM media_metadata;")
    }

    public func countMatchedMetadata() -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM media_metadata WHERE status = 'matched';", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    // MARK: - Favourites

    public func loadFavouriteKeys() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT item_key FROM media_favourites;", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var keys = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            keys.insert(columnText(stmt, 0))
        }
        return keys
    }

    public func setFavourite(itemKey: String, isFavourite: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        var stmt: OpaquePointer?
        let sql = isFavourite
            ? "INSERT OR REPLACE INTO media_favourites (item_key, created_at) VALUES (?, ?);"
            : "DELETE FROM media_favourites WHERE item_key = ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, itemKey)
        if isFavourite {
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
        }
        sqlite3_step(stmt)
    }

    private func readMetadataRow(_ stmt: OpaquePointer?) -> MediaMetadataRecord {
        let genresStr = columnText(stmt, 13)
        let genres = (genresStr.data(using: .utf8).flatMap {
            try? JSONDecoder().decode([String].self, from: $0)
        }) ?? []
        return MediaMetadataRecord(
            id: columnText(stmt, 0),
            kind: MediaMetadataRecord.Kind(rawValue: columnText(stmt, 1)) ?? .movie,
            provider: MediaMetadataRecord.Provider(rawValue: columnText(stmt, 2)) ?? .tvmaze,
            externalID: columnText(stmt, 3),
            status: MediaMetadataRecord.Status(rawValue: columnText(stmt, 4)) ?? .matched,
            title: columnText(stmt, 5),
            originalTitle: columnText(stmt, 6),
            tagline: columnText(stmt, 7),
            overview: columnText(stmt, 8),
            year: columnOptionalInt(stmt, 9),
            releaseDate: columnOptionalText(stmt, 10),
            runtimeMinutes: columnOptionalInt(stmt, 11),
            certification: columnOptionalText(stmt, 12),
            genres: genres,
            tmdbRating: columnOptionalInt(stmt, 14),
            imdbRating: columnOptionalDouble(stmt, 15),
            rottenTomatoesRating: columnOptionalInt(stmt, 16),
            audienceRating: columnOptionalInt(stmt, 17),
            posterLocalPath: columnOptionalText(stmt, 18),
            backdropLocalPath: columnOptionalText(stmt, 19),
            logoLocalPath: columnOptionalText(stmt, 20),
            totalSeasons: columnOptionalInt(stmt, 21),
            totalEpisodes: columnOptionalInt(stmt, 22),
            fetchedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 23))
        )
    }
}
