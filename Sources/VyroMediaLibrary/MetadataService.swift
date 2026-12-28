import CryptoKit
import Foundation
import Network
import Security
import VyroPersistence

/// Keychain storage for optional user-supplied metadata API keys (TMDB & OMDb).
public enum MetadataKeychain {
    private static let service = "com.vyro.player.metadata"

    public static let tmdbKeyAccount = "tmdb_api_key"
    public static let omdbKeyAccount = "omdb_api_key"

    public static func save(_ value: String, account: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !trimmed.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    public static func read(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Offline-first background metadata fetcher.
/// - Never shows internet connection popups when offline.
/// - Silently queues missing items while offline and auto-syncs the moment `NWPathMonitor` reports connectivity.
/// - Permanently caches structured info in SQLite + all artwork (posters, banners, logos, stills, cast portraits)
///   under `~/Library/Application Support/Vyro/MetadataCache/` so playback and details work 100% offline forever.
///
/// Provider waterfall:
/// - **TMDB** (optional free key in Settings): Infuse-grade movies & TV backdrops, transparent logos, ratings, cast.
/// - **OMDb** (optional key): adds IMDb + Rotten Tomatoes ratings badges alongside TMDB.
/// - **TVMaze** (zero API key, built-in): full TV series banners, posters, episode lists/names/stills, ratings & cast!
/// - **iTunes Search** (zero API key, built-in): movie posters, synopses, year, runtime, MPAA rating & genre!
@MainActor
public final class MetadataService: ObservableObject {
    @Published public private(set) var isOnline: Bool = false
    @Published public private(set) var isSyncing: Bool = false
    @Published public private(set) var cachedCount: Int = 0
    @Published public private(set) var links: [String: MediaMetadataLink] = [:]
    @Published public private(set) var metadataByID: [String: MediaMetadataRecord] = [:]
    @Published public private(set) var episodesByMetadataID: [String: [MediaEpisodeRecord]] = [:]
    @Published public private(set) var castByMetadataID: [String: [MediaCastRecord]] = [:]
    @Published public var autoFetchEnabled: Bool {
        didSet { UserDefaults.standard.set(autoFetchEnabled, forKey: Self.autoFetchKey) }
    }
    @Published public private(set) var hasTMDBKey: Bool = false
    @Published public private(set) var hasOMDbKey: Bool = false

    private static let autoFetchKey = "vyro.metadata.autoFetchEnabled"

    private let database: VyroDatabase?
    private let cacheRootURL: URL
    private let session: URLSession
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.vyro.metadata.network", qos: .utility)

    private var pendingItems: [MediaItem] = []
    private var activeTask: Task<Void, Never>?
    private var inFlightPaths = Set<String>()
    private var castUpgradeAttemptedIDs = Set<String>()

    public init(database: VyroDatabase?) {
        self.database = database
        self.autoFetchEnabled = UserDefaults.standard.object(forKey: Self.autoFetchKey) as? Bool ?? true

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.cacheRootURL = appSupport.appendingPathComponent("Vyro/MetadataCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheRootURL, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)

        refreshAPIKeyStatus()
        reloadFromDisk()
        startNetworkMonitor()
    }

    deinit {
        monitor.cancel()
        activeTask?.cancel()
    }

    public func refreshAPIKeyStatus() {
        hasTMDBKey = !MetadataKeychain.read(account: MetadataKeychain.tmdbKeyAccount).isEmpty
        hasOMDbKey = !MetadataKeychain.read(account: MetadataKeychain.omdbKeyAccount).isEmpty
    }

    public func reloadFromDisk() {
        guard let database else { return }
        let loadedLinks = database.loadAllMetadataLinks()
        let loadedMeta = database.loadAllMediaMetadata()
        var loadedEps: [String: [MediaEpisodeRecord]] = [:]
        var loadedCast: [String: [MediaCastRecord]] = [:]
        for id in loadedMeta.keys {
            let eps = database.loadEpisodes(for: id)
            if !eps.isEmpty { loadedEps[id] = eps }
            let cast = database.loadCast(for: id)
            if !cast.isEmpty { loadedCast[id] = cast }
        }
        links = loadedLinks
        metadataByID = loadedMeta
        episodesByMetadataID = loadedEps
        castByMetadataID = loadedCast
        cachedCount = loadedMeta.values.filter { $0.status == .matched }.count
    }

    public func metadata(for path: String) -> MediaMetadataRecord? {
        guard let link = links[path] else { return nil }
        return metadataByID[link.metadataID]
    }

    public func link(for path: String) -> MediaMetadataLink? {
        links[path]
    }

    public func episodes(for metadataID: String) -> [MediaEpisodeRecord] {
        episodesByMetadataID[metadataID] ?? []
    }

    public func cast(for metadataID: String) -> [MediaCastRecord] {
        castByMetadataID[metadataID] ?? []
    }

    public func enqueueSync(items: [MediaItem], force: Bool = false) {
        guard !items.isEmpty else { return }
        guard force || autoFetchEnabled else { return }

        var toQueue: [MediaItem] = []
        for item in items {
            if inFlightPaths.contains(item.path) { continue }
            if !force, let link = links[item.path], let existing = metadataByID[link.metadataID] {
                if existing.status == .matched {
                    // Auto-upgrade legacy Cinemeta movie entries with missing cast portraits or low-res posters.
                    if existing.provider == .cinemeta,
                       existing.kind == .movie,
                       !castUpgradeAttemptedIDs.contains(existing.id) {
                        let cachedCast = castByMetadataID[existing.id] ?? []
                        let missingPortraits = cachedCast.isEmpty || cachedCast.allSatisfy({ $0.profileLocalPath == nil })
                        let posterIsLowRes: Bool = {
                            guard let p = existing.posterLocalPath,
                                  let attrs = try? FileManager.default.attributesOfItem(atPath: p),
                                  let size = attrs[.size] as? Int else {
                                return true
                            }
                            return size < 100_000
                        }()
                        if missingPortraits || posterIsLowRes {
                            castUpgradeAttemptedIDs.insert(existing.id)
                            toQueue.append(item)
                        }
                    }
                    continue
                }
                // Automatically retry legacy iTunes notFound entries now that Cinemeta/IMDb is enabled!
                if existing.status == .notFound && existing.provider != .itunes && Date().timeIntervalSince(existing.fetchedAt) < 86_400 {
                    continue
                }
            }
            toQueue.append(item)
        }

        if toQueue.isEmpty { return }

        // Merge into pendingItems deduplicating by path.
        var existingPaths = Set(pendingItems.map(\.path))
        for item in toQueue where existingPaths.insert(item.path).inserted {
            pendingItems.append(item)
        }

        if isOnline {
            startSyncLoop()
        }
        // When offline: stay completely silent — NWPathMonitor will call startSyncLoop() automatically!
    }

    public func refreshItem(_ item: MediaItem) {
        database?.deleteMetadataLink(for: item.path)
        links.removeValue(forKey: item.path)
        enqueueSync(items: [item], force: true)
    }

    public func refreshAll(items: [MediaItem]) {
        enqueueSync(items: items, force: true)
    }

    public func clearCache() {
        activeTask?.cancel()
        activeTask = nil
        pendingItems.removeAll()
        inFlightPaths.removeAll()
        database?.clearAllMetadata()
        try? FileManager.default.removeItem(at: cacheRootURL)
        try? FileManager.default.createDirectory(at: cacheRootURL, withIntermediateDirectories: true)
        links = [:]
        metadataByID = [:]
        episodesByMetadataID = [:]
        castByMetadataID = [:]
        cachedCount = 0
        isSyncing = false
    }

    // MARK: - Network Reachability (Silent Background Auto-Sync)

    private func startNetworkMonitor() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = (path.status == .satisfied)
            Task { @MainActor in
                guard let self else { return }
                let becameOnline = !self.isOnline && online
                self.isOnline = online
                if becameOnline && self.autoFetchEnabled && !self.pendingItems.isEmpty {
                    self.startSyncLoop()
                }
            }
        }
        monitor.start(queue: monitorQueue)
    }

    private func startSyncLoop() {
        guard activeTask == nil, !pendingItems.isEmpty, isOnline else { return }
        isSyncing = true
        let tmdbKey = MetadataKeychain.read(account: MetadataKeychain.tmdbKeyAccount)
        let omdbKey = MetadataKeychain.read(account: MetadataKeychain.omdbKeyAccount)

        activeTask = Task { [weak self] in
            guard let self else { return }
            // Group TV episodes by showKey first so we only hit the API ONCE per show!
            var processedShows = Set<String>()

            while !self.pendingItems.isEmpty && !Task.isCancelled && self.isOnline {
                let item = self.pendingItems.removeFirst()
                self.inFlightPaths.insert(item.path)

                let parsed = FilenameParser.parse(
                    fileName: item.fileName,
                    folderName: URL(fileURLWithPath: item.folderPath).lastPathComponent
                )

                // If another episode of the same show was already fetched in this run, link right away!
                if parsed.kind == .episode, let showKey = parsed.normalizedShowKey,
                   let cachedShowID = self.findCachedShowID(matchingShowKey: showKey, preferredProvider: tmdbKey.isEmpty ? nil : .tmdb) {
                    let link = MediaMetadataLink(
                        mediaPath: item.path,
                        metadataID: cachedShowID,
                        seasonNumber: parsed.seasonNumber ?? 1,
                        episodeNumber: parsed.episodeNumber ?? 1
                    )
                    self.database?.saveMediaMetadataLink(link)
                    self.links[item.path] = link
                    self.inFlightPaths.remove(item.path)
                    continue
                }

                // Skip duplicate network lookup if this show already failed/succeeded in this batch.
                if parsed.kind == .episode, let showKey = parsed.normalizedShowKey, processedShows.contains(showKey) {
                    self.inFlightPaths.remove(item.path)
                    continue
                }

                do {
                    if let result = try await self.fetchMetadata(
                        for: item,
                        parsed: parsed,
                        tmdbKey: tmdbKey,
                        omdbKey: omdbKey
                    ) {
                        self.database?.saveMediaMetadata(result.record, episodes: result.episodes, cast: result.cast)
                        let link = MediaMetadataLink(
                            mediaPath: item.path,
                            metadataID: result.record.id,
                            seasonNumber: parsed.seasonNumber,
                            episodeNumber: parsed.episodeNumber
                        )
                        self.database?.saveMediaMetadataLink(link)

                        self.metadataByID[result.record.id] = result.record
                        if !result.episodes.isEmpty {
                            self.episodesByMetadataID[result.record.id] = result.episodes
                        }
                        if !result.cast.isEmpty {
                            self.castByMetadataID[result.record.id] = result.cast
                        }
                        self.links[item.path] = link
                        if parsed.kind == .episode, let showKey = parsed.normalizedShowKey {
                            processedShows.insert(showKey)
                            // Link all queued sibling episodes for the same show right now!
                            let siblings = self.pendingItems.filter { sibling in
                                sibling.showKey == showKey
                            }
                            for sib in siblings {
                                let sibLink = MediaMetadataLink(
                                    mediaPath: sib.path,
                                    metadataID: result.record.id,
                                    seasonNumber: sib.seasonNumber ?? 1,
                                    episodeNumber: sib.episodeNumber ?? 1
                                )
                                self.database?.saveMediaMetadataLink(sibLink)
                                self.links[sib.path] = sibLink
                            }
                            self.pendingItems.removeAll { $0.showKey == showKey }
                        }
                        self.cachedCount = self.metadataByID.values.filter { $0.status == .matched }.count
                    } else {
                        // Confirmed zero matches while online — cache negative result gently so we don't spam.
                        let notFoundID = "nf:\(parsed.normalizedShowKey ?? item.path)"
                        let nf = MediaMetadataRecord(
                            id: notFoundID,
                            kind: parsed.kind == .episode ? .tvShow : .movie,
                            provider: tmdbKey.isEmpty ? (parsed.kind == .episode ? .tvmaze : .itunes) : .tmdb,
                            externalID: "none",
                            status: .notFound,
                            title: parsed.title,
                            year: parsed.year
                        )
                        self.database?.saveMediaMetadata(nf)
                        let link = MediaMetadataLink(
                            mediaPath: item.path,
                            metadataID: notFoundID,
                            seasonNumber: parsed.seasonNumber,
                            episodeNumber: parsed.episodeNumber
                        )
                        self.database?.saveMediaMetadataLink(link)
                        self.metadataByID[notFoundID] = nf
                        self.links[item.path] = link
                    }
                } catch {
                    // Transient network failure: do NOT mark notFound and do NOT show any popup.
                    // Re-queue quietly so next reconnect/sync retries automatically!
                    if !self.pendingItems.contains(where: { $0.path == item.path }) {
                        self.pendingItems.append(item)
                    }
                    self.inFlightPaths.remove(item.path)
                    break
                }

                self.inFlightPaths.remove(item.path)
            }

            self.activeTask = nil
            self.isSyncing = false
        }
    }

    private func findCachedShowID(matchingShowKey showKey: String, preferredProvider: MediaMetadataRecord.Provider?) -> String? {
        for (path, link) in links {
            guard let meta = metadataByID[link.metadataID],
                  meta.kind == .tvShow,
                  meta.status == .matched else { continue }
            if let preferredProvider, meta.provider != preferredProvider { continue }
            let existingParsed = FilenameParser.parse(fileName: URL(fileURLWithPath: path).lastPathComponent)
            if existingParsed.normalizedShowKey == showKey {
                return meta.id
            }
            if FilenameParser.normalizeKey(meta.title) == showKey {
                return meta.id
            }
        }
        return nil
    }

    // MARK: - Provider Waterfall

    private struct FetchResult {
        let record: MediaMetadataRecord
        let episodes: [MediaEpisodeRecord]
        let cast: [MediaCastRecord]
    }

    private func fetchMetadata(
        for item: MediaItem,
        parsed: ParsedMediaFilename,
        tmdbKey: String,
        omdbKey: String
    ) async throws -> FetchResult? {
        if !tmdbKey.isEmpty {
            if parsed.kind == .episode {
                if let res = try await fetchTMDBTVShow(parsed: parsed, apiKey: tmdbKey, omdbKey: omdbKey) {
                    return res
                }
            } else {
                if let res = try await fetchTMDBMovie(item: item, parsed: parsed, apiKey: tmdbKey, omdbKey: omdbKey) {
                    return res
                }
            }
        }

        // Zero-API-key built-in providers!
        if parsed.kind == .episode {
            return try await fetchTVMazeShow(parsed: parsed)
        } else {
            if let cinemeta = try await fetchCinemetaMovie(parsed: parsed) {
                return cinemeta
            }
            return try await fetchITunesMovie(item: item, parsed: parsed)
        }
    }

    // MARK: - Free IMDb Suggestion + Cinemeta (Zero API Key — Full Backdrops, Logos, Posters & IMDb Rating!)

    private func fetchCinemetaMovie(parsed: ParsedMediaFilename) async throws -> FetchResult? {
        var queries: [String] = []
        for candidate in [parsed.title] + parsed.fallbackTitles {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !queries.contains(trimmed) {
                queries.append(trimmed)
            }
            let dehyphenated = trimmed
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !dehyphenated.isEmpty && !queries.contains(dehyphenated) {
                queries.append(dehyphenated)
            }
        }

        var matchedIMDbID: String?
        var imdbPosterURL: String?
        for q in queries {
            if let year = parsed.year,
               let hit = try await searchIMDbSuggestion(query: "\(q) \(year)", expectedYear: year, isMovie: true) {
                matchedIMDbID = hit.id
                imdbPosterURL = hit.posterURL
                break
            }
            if let hit = try await searchIMDbSuggestion(query: q, expectedYear: parsed.year, isMovie: true) {
                matchedIMDbID = hit.id
                imdbPosterURL = hit.posterURL
                break
            }
        }

        guard let imdbID = matchedIMDbID,
              let metaURL = URL(string: "https://v3-cinemeta.strem.io/meta/movie/\(imdbID).json") else {
            return nil
        }

        let (data, response) = try await session.data(from: metaURL)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return nil
        }
        guard let envelope = try? JSONDecoder().decode(CinemetaEnvelope.self, from: data) else {
            return nil
        }
        let meta = envelope.meta
        let metaID = "cinemeta:movie:\(imdbID)"

        // Prefer IMDb's crisp 1000px JPEG poster (vs Cinemeta's heavily compressed 500px WebP),
        // then Metahub /large/ as fallback.
        let metahubLargePoster = meta.poster?
            .replacingOccurrences(of: "/small/", with: "/large/")
            .replacingOccurrences(of: "/medium/", with: "/large/")
            ?? "https://images.metahub.space/poster/large/\(imdbID)/img"
        let posterURL = imdbPosterURL ?? metahubLargePoster
        let backdropURL = meta.background?.replacingOccurrences(of: "/medium/", with: "/large/")
            ?? "https://images.metahub.space/background/large/\(imdbID)/img"
        let logoURL = meta.logo ?? "https://images.metahub.space/logo/medium/\(imdbID)/img"

        async let posterFetch = downloadImage(urlString: posterURL, bucket: "posters", key: "\(metaID)_poster_hd")
        async let backdropFetch = downloadImage(urlString: backdropURL, bucket: "backdrops", key: "\(metaID)_backdrop")
        async let logoFetch = downloadImage(urlString: logoURL, bucket: "logos", key: "\(metaID)_logo")
        async let wikidataCastFetch = fetchWikidataMovieCast(imdbID: imdbID, metaID: metaID)

        var posterLocal = await posterFetch
        if posterLocal == nil && posterURL != metahubLargePoster {
            posterLocal = await downloadImage(urlString: metahubLargePoster, bucket: "posters", key: "\(metaID)_poster_hd")
        }
        let backdropLocal = await backdropFetch
        let logoLocal = await logoFetch
        let wikidataCast = await wikidataCastFetch

        var castRecords: [MediaCastRecord]
        if !wikidataCast.isEmpty {
            castRecords = wikidataCast
        } else {
            castRecords = []
            for (idx, director) in (meta.director ?? []).prefix(3).enumerated() {
                castRecords.append(MediaCastRecord(metadataID: metaID, name: director, role: "Director", isCrew: true, sortOrder: idx))
            }
            for (idx, actor) in (meta.cast ?? []).prefix(20).enumerated() {
                castRecords.append(MediaCastRecord(metadataID: metaID, name: actor, role: "", isCrew: false, sortOrder: idx))
            }
        }
        // Fill any missing actor/director portraits using TVMaze's free People search.
        castRecords = await fillMissingCastPortraits(castRecords)

        let parsedYear = meta.year.flatMap { Int($0.prefix(4)) } ?? parsed.year
        let runtimeMin = meta.runtime.flatMap { Int($0.filter(\.isNumber)) }
        let imdbScore = meta.imdbRating.flatMap { Double($0) }
        let releaseDate = meta.released.map { String($0.prefix(10)) }

        let record = MediaMetadataRecord(
            id: metaID,
            kind: .movie,
            provider: .cinemeta,
            externalID: imdbID,
            status: .matched,
            title: meta.name,
            originalTitle: meta.name,
            overview: meta.description ?? "",
            year: parsedYear,
            releaseDate: releaseDate,
            runtimeMinutes: runtimeMin,
            genres: meta.genres ?? meta.genre ?? [],
            imdbRating: imdbScore,
            posterLocalPath: posterLocal,
            backdropLocalPath: backdropLocal,
            logoLocalPath: logoLocal
        )
        return FetchResult(record: record, episodes: [], cast: castRecords)
    }

    private func fetchWikidataMovieCast(imdbID: String, metaID: String) async -> [MediaCastRecord] {
        let sparql = """
        SELECT ?personLabel ?isDir ?charLabel ?img WHERE {
          ?film wdt:P345 "\(imdbID)".
          { ?film wdt:P57 ?person. BIND(1 AS ?isDir) }
          UNION
          { ?film p:P161 ?stmt. ?stmt ps:P161 ?person. BIND(0 AS ?isDir) OPTIONAL { ?stmt pq:P453 ?char. } }
          UNION
          { ?film p:P725 ?stmt. ?stmt ps:P725 ?person. BIND(0 AS ?isDir) OPTIONAL { ?stmt pq:P453 ?char. } }
          OPTIONAL { ?person wdt:P18 ?img. }
          SERVICE wikibase:label { bd:serviceParam wikibase:language "en". }
        } LIMIT 80
        """
        var comps = URLComponents(string: "https://query.wikidata.org/sparql")!
        comps.queryItems = [URLQueryItem(name: "query", value: sparql)]
        guard let url = comps.url else { return [] }

        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
        req.setValue("VyroPlayer/0.1 (macOS; offline-metadata-cache)", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(WikidataSPARQLResponse.self, from: data) else {
            return []
        }

        struct Candidate {
            let name: String
            let isCrew: Bool
            var role: String
            var imageURL: String?
        }

        func isRawQID(_ s: String) -> Bool {
            s.hasPrefix("Q") && s.count > 1 && s.dropFirst().allSatisfy(\.isNumber)
        }

        var seenIndex: [String: Int] = [:]
        var candidates: [Candidate] = []

        for row in decoded.results.bindings {
            let rawName = row.personLabel?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawName.isEmpty, !isRawQID(rawName) else { continue }
            let isDir = (row.isDir?.value == "1")
            let rawChar = row.charLabel?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let role = isDir ? "Director" : (isRawQID(rawChar) ? "" : rawChar)
            let img = normalizedWikimediaThumbnailURL(row.img?.value)
            let dedupKey = "\(isDir ? "d" : "c"):\(rawName.lowercased())"

            if let idx = seenIndex[dedupKey] {
                if candidates[idx].role.isEmpty && !role.isEmpty { candidates[idx].role = role }
                if candidates[idx].imageURL == nil && img != nil { candidates[idx].imageURL = img }
            } else {
                seenIndex[dedupKey] = candidates.count
                candidates.append(Candidate(name: rawName, isCrew: isDir, role: role, imageURL: img))
            }
        }

        let directors = Array(candidates.filter(\.isCrew).prefix(3))
        let cast = Array(candidates.filter { !$0.isCrew }.prefix(24))
        let ordered = directors + cast
        guard !ordered.isEmpty else { return [] }

        let indexedResults = await withTaskGroup(of: (Int, MediaCastRecord).self) { group in
            for (idx, person) in ordered.enumerated() {
                let crewCount = directors.count
                let sortOrder = person.isCrew ? idx : (idx - crewCount)
                group.addTask { [self] in
                    let portraitKey = "wd_p_\(person.name.lowercased())"
                    let localPath = await self.downloadImage(
                        urlString: person.imageURL,
                        bucket: "cast",
                        key: portraitKey
                    )
                    let rec = MediaCastRecord(
                        metadataID: metaID,
                        name: person.name,
                        role: person.role,
                        isCrew: person.isCrew,
                        profileLocalPath: localPath,
                        sortOrder: sortOrder
                    )
                    return (idx, rec)
                }
            }
            var pairs: [(Int, MediaCastRecord)] = []
            for await pair in group { pairs.append(pair) }
            return pairs.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return indexedResults
    }

    private func normalizedWikimediaThumbnailURL(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("http://commons.wikimedia.org/") {
            s = "https://" + s.dropFirst("http://".count)
        }
        if s.contains("commons.wikimedia.org/wiki/Special:FilePath/") && !s.contains("width=") {
            s += s.contains("?") ? "&width=240" : "?width=240"
        }
        return s
    }

    private func fillMissingCastPortraits(_ cast: [MediaCastRecord]) async -> [MediaCastRecord] {
        let missingIndices = cast.indices.filter { cast[$0].profileLocalPath == nil }.prefix(12)
        guard !missingIndices.isEmpty else { return cast }

        var updated = cast
        let fetched = await withTaskGroup(of: (Int, String?).self) { group in
            for idx in missingIndices {
                let name = cast[idx].name
                group.addTask { [self] in
                    guard var comps = URLComponents(string: "https://api.tvmaze.com/search/people") else {
                        return (idx, nil)
                    }
                    comps.queryItems = [URLQueryItem(name: "q", value: name)]
                    guard let url = comps.url,
                          let (data, response) = try? await self.session.data(from: url),
                          let http = response as? HTTPURLResponse,
                          (200...299).contains(http.statusCode),
                          let hits = try? JSONDecoder().decode([TVMazePersonSearchHit].self, from: data),
                          let match = hits.first(where: { $0.person.name.caseInsensitiveCompare(name) == .orderedSame }) ?? hits.first,
                          let imgURL = match.person.image?.medium ?? match.person.image?.original else {
                        return (idx, nil)
                    }
                    let local = await self.downloadImage(urlString: imgURL, bucket: "cast", key: "tvmaze_p_\(match.person.id)")
                    return (idx, local)
                }
            }
            var pairs: [(Int, String?)] = []
            for await pair in group { pairs.append(pair) }
            return pairs
        }

        for (idx, path) in fetched {
            if let path {
                let old = updated[idx]
                updated[idx] = MediaCastRecord(
                    metadataID: old.metadataID,
                    name: old.name,
                    role: old.role,
                    isCrew: old.isCrew,
                    profileLocalPath: path,
                    sortOrder: old.sortOrder
                )
            }
        }
        return updated
    }

    private func searchIMDbSuggestion(query: String, expectedYear: Int?, isMovie: Bool) async throws -> (id: String, posterURL: String?)? {
        let cleaned = query.lowercased()
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ":", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = cleaned.first, first.isLetter || first.isNumber else { return nil }
        guard let encoded = cleaned.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://v3.sg.media-imdb.com/suggestion/\(first)/\(encoded).json") else {
            return nil
        }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return nil
        }
        guard let decoded = try? JSONDecoder().decode(IMDbSuggestionResponse.self, from: data) else {
            return nil
        }
        let candidates = (decoded.d ?? []).filter { item in
            guard item.id.hasPrefix("tt") else { return false }
            let qid = (item.qid ?? "").lowercased()
            if isMovie {
                return qid == "movie" || qid == "tvmovie" || qid.isEmpty
            } else {
                return qid == "tvseries" || qid == "tvminiseries"
            }
        }
        let chosen: IMDbSuggestionItem?
        if let expectedYear,
           let exact = candidates.first(where: { $0.y == expectedYear }) {
            chosen = exact
        } else {
            chosen = candidates.first
        }
        guard let chosen else { return nil }
        let hdPoster: String? = chosen.i?.imageUrl.map { raw in
            raw.replacingOccurrences(of: "._V1_.jpg", with: "._V1_FMjpg_UX1000_.jpg")
        }
        return (chosen.id, hdPoster)
    }

    // MARK: - TMDB (Full Infuse Quality: Backdrops, Transparent Logos, Cast, Ratings, Seasons)

    private func makeTMDBRequest(path: String, queryItems: [URLQueryItem] = [], apiKey: String) -> URLRequest? {
        var components = URLComponents(string: "https://api.themoviedb.org/3\(path)")!
        var items = queryItems
        let isBearer = apiKey.hasPrefix("eyJ") || apiKey.count > 40
        if !isBearer {
            items.append(URLQueryItem(name: "api_key", value: apiKey))
        }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if isBearer {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func fetchTMDBMovie(
        item: MediaItem,
        parsed: ParsedMediaFilename,
        apiKey: String,
        omdbKey: String
    ) async throws -> FetchResult? {
        let queries = [parsed.title] + parsed.fallbackTitles
        var matchedID: Int?

        for q in queries where !q.isEmpty {
            var qItems = [URLQueryItem(name: "query", value: q)]
            if let year = parsed.year {
                qItems.append(URLQueryItem(name: "year", value: String(year)))
            }
            if let req = makeTMDBRequest(path: "/search/movie", queryItems: qItems, apiKey: apiKey) {
                let (data, _) = try await session.data(for: req)
                let decoded = try? JSONDecoder().decode(TMDBSearchResponse.self, from: data)
                if let first = decoded?.results.first {
                    matchedID = first.id
                    break
                }
            }
            // Retry without year hint if year caused a mismatch
            if parsed.year != nil,
               let req = makeTMDBRequest(path: "/search/movie", queryItems: [URLQueryItem(name: "query", value: q)], apiKey: apiKey) {
                let (data, _) = try await session.data(for: req)
                let decoded = try? JSONDecoder().decode(TMDBSearchResponse.self, from: data)
                if let first = decoded?.results.first {
                    matchedID = first.id
                    break
                }
            }
        }

        guard let tmdbID = matchedID,
              let detailReq = makeTMDBRequest(
                  path: "/movie/\(tmdbID)",
                  queryItems: [
                      URLQueryItem(name: "append_to_response", value: "credits,images,release_dates,external_ids"),
                      URLQueryItem(name: "include_image_language", value: "en,null")
                  ],
                  apiKey: apiKey
              ) else {
            return nil
        }

        let (data, _) = try await session.data(for: detailReq)
        guard let detail = try? JSONDecoder().decode(TMDBMovieDetail.self, from: data) else { return nil }

        let metaID = "tmdb:movie:\(tmdbID)"
        let posterLocal = await downloadImage(urlString: tmdbImageURL(detail.posterPath, size: "w780"), bucket: "posters", key: "\(metaID)_poster")
        let backdropLocal = await downloadImage(urlString: tmdbImageURL(detail.backdropPath, size: "w1280"), bucket: "backdrops", key: "\(metaID)_backdrop")
        let logoPath = pickBestLogo(detail.images?.logos ?? [])
        let logoLocal = await downloadImage(urlString: tmdbImageURL(logoPath, size: "w500"), bucket: "logos", key: "\(metaID)_logo")

        var imdbRating: Double?
        var rtRating: Int?
        var audienceRating: Int?
        if !omdbKey.isEmpty, let imdbID = detail.externalIDs?.imdbID, !imdbID.isEmpty {
            let extra = await fetchOMDbRatings(imdbID: imdbID, apiKey: omdbKey)
            imdbRating = extra.imdb
            rtRating = extra.rottenTomatoes
            audienceRating = extra.audience
        }

        var castRecords: [MediaCastRecord] = []
        let directors = (detail.credits?.crew ?? []).filter { $0.job?.lowercased() == "director" }.prefix(3)
        for (idx, dir) in directors.enumerated() {
            let portrait = await downloadImage(urlString: tmdbImageURL(dir.profilePath, size: "w185"), bucket: "cast", key: "tmdb_p_\(dir.id ?? idx)")
            castRecords.append(MediaCastRecord(metadataID: metaID, name: dir.name, role: "Director", isCrew: true, profileLocalPath: portrait, sortOrder: idx))
        }
        let actors = (detail.credits?.cast ?? []).prefix(16)
        for (idx, actor) in actors.enumerated() {
            let portrait = await downloadImage(urlString: tmdbImageURL(actor.profilePath, size: "w185"), bucket: "cast", key: "tmdb_p_\(actor.id ?? idx)")
            castRecords.append(MediaCastRecord(metadataID: metaID, name: actor.name, role: actor.character ?? "", isCrew: false, profileLocalPath: portrait, sortOrder: idx))
        }

        let year = detail.releaseDate.flatMap { Int($0.prefix(4)) }
        let cert = extractMovieCertification(detail.releaseDates)
        let tmdbPct = detail.voteAverage.map { Int(($0 * 10).rounded()) }

        let record = MediaMetadataRecord(
            id: metaID,
            kind: .movie,
            provider: .tmdb,
            externalID: String(tmdbID),
            status: .matched,
            title: detail.title,
            originalTitle: detail.originalTitle ?? "",
            tagline: detail.tagline ?? "",
            overview: detail.overview ?? "",
            year: year,
            releaseDate: detail.releaseDate,
            runtimeMinutes: detail.runtime,
            certification: cert,
            genres: (detail.genres ?? []).map(\.name),
            tmdbRating: tmdbPct,
            imdbRating: imdbRating,
            rottenTomatoesRating: rtRating,
            audienceRating: audienceRating,
            posterLocalPath: posterLocal,
            backdropLocalPath: backdropLocal,
            logoLocalPath: logoLocal
        )
        return FetchResult(record: record, episodes: [], cast: castRecords)
    }

    private func fetchTMDBTVShow(
        parsed: ParsedMediaFilename,
        apiKey: String,
        omdbKey: String
    ) async throws -> FetchResult? {
        let queries = [parsed.title] + parsed.fallbackTitles
        var matchedID: Int?

        for q in queries where !q.isEmpty {
            if let req = makeTMDBRequest(path: "/search/tv", queryItems: [URLQueryItem(name: "query", value: q)], apiKey: apiKey) {
                let (data, _) = try await session.data(for: req)
                let decoded = try? JSONDecoder().decode(TMDBSearchResponse.self, from: data)
                if let first = decoded?.results.first {
                    matchedID = first.id
                    break
                }
            }
        }

        guard let tmdbID = matchedID,
              let detailReq = makeTMDBRequest(
                  path: "/tv/\(tmdbID)",
                  queryItems: [
                      URLQueryItem(name: "append_to_response", value: "credits,images,content_ratings,external_ids"),
                      URLQueryItem(name: "include_image_language", value: "en,null")
                  ],
                  apiKey: apiKey
              ) else {
            return nil
        }

        let (data, _) = try await session.data(for: detailReq)
        guard let detail = try? JSONDecoder().decode(TMDBTVDetail.self, from: data) else { return nil }

        let metaID = "tmdb:tv:\(tmdbID)"
        let posterLocal = await downloadImage(urlString: tmdbImageURL(detail.posterPath, size: "w780"), bucket: "posters", key: "\(metaID)_poster")
        let backdropLocal = await downloadImage(urlString: tmdbImageURL(detail.backdropPath, size: "w1280"), bucket: "backdrops", key: "\(metaID)_backdrop")
        let logoPath = pickBestLogo(detail.images?.logos ?? [])
        let logoLocal = await downloadImage(urlString: tmdbImageURL(logoPath, size: "w500"), bucket: "logos", key: "\(metaID)_logo")

        var episodeRecords: [MediaEpisodeRecord] = []
        let seasonNum = parsed.seasonNumber ?? 1
        if let seasonReq = makeTMDBRequest(path: "/tv/\(tmdbID)/season/\(seasonNum)", apiKey: apiKey),
           let (seasonData, _) = try? await session.data(for: seasonReq),
           let season = try? JSONDecoder().decode(TMDBSeasonDetail.self, from: seasonData) {
            for ep in season.episodes {
                let stillLocal = await downloadImage(urlString: tmdbImageURL(ep.stillPath, size: "w500"), bucket: "stills", key: "\(metaID)_s\(seasonNum)e\(ep.episodeNumber)")
                episodeRecords.append(
                    MediaEpisodeRecord(
                        metadataID: metaID,
                        seasonNumber: ep.seasonNumber,
                        episodeNumber: ep.episodeNumber,
                        title: ep.name,
                        overview: ep.overview ?? "",
                        airDate: ep.airDate,
                        runtimeMinutes: ep.runtime,
                        rating: ep.voteAverage,
                        stillLocalPath: stillLocal
                    )
                )
            }
        }

        var imdbRating: Double?
        var rtRating: Int?
        var audienceRating: Int?
        if !omdbKey.isEmpty, let imdbID = detail.externalIDs?.imdbID, !imdbID.isEmpty {
            let extra = await fetchOMDbRatings(imdbID: imdbID, apiKey: omdbKey)
            imdbRating = extra.imdb
            rtRating = extra.rottenTomatoes
            audienceRating = extra.audience
        }

        var castRecords: [MediaCastRecord] = []
        let creators = (detail.createdBy ?? []).prefix(2)
        for (idx, creator) in creators.enumerated() {
            let portrait = await downloadImage(urlString: tmdbImageURL(creator.profilePath, size: "w185"), bucket: "cast", key: "tmdb_p_\(creator.id ?? idx)")
            castRecords.append(MediaCastRecord(metadataID: metaID, name: creator.name, role: "Creator", isCrew: true, profileLocalPath: portrait, sortOrder: idx))
        }
        for (idx, actor) in (detail.credits?.cast ?? []).prefix(16).enumerated() {
            let portrait = await downloadImage(urlString: tmdbImageURL(actor.profilePath, size: "w185"), bucket: "cast", key: "tmdb_p_\(actor.id ?? idx)")
            castRecords.append(MediaCastRecord(metadataID: metaID, name: actor.name, role: actor.character ?? "", isCrew: false, profileLocalPath: portrait, sortOrder: idx))
        }

        let year = detail.firstAirDate.flatMap { Int($0.prefix(4)) }
        let cert = extractTVCertification(detail.contentRatings)
        let tmdbPct = detail.voteAverage.map { Int(($0 * 10).rounded()) }

        let record = MediaMetadataRecord(
            id: metaID,
            kind: .tvShow,
            provider: .tmdb,
            externalID: String(tmdbID),
            status: .matched,
            title: detail.name,
            originalTitle: detail.originalName ?? "",
            tagline: detail.tagline ?? "",
            overview: detail.overview ?? "",
            year: year,
            releaseDate: detail.firstAirDate,
            runtimeMinutes: detail.episodeRunTime?.first,
            certification: cert,
            genres: (detail.genres ?? []).map(\.name),
            tmdbRating: tmdbPct,
            imdbRating: imdbRating,
            rottenTomatoesRating: rtRating,
            audienceRating: audienceRating,
            posterLocalPath: posterLocal,
            backdropLocalPath: backdropLocal,
            logoLocalPath: logoLocal,
            totalSeasons: detail.numberOfSeasons,
            totalEpisodes: detail.numberOfEpisodes
        )
        return FetchResult(record: record, episodes: episodeRecords, cast: castRecords)
    }

    // MARK: - TVMaze (100% Free, Zero API Key — Full TV Shows, Episodes, Stills, Cast & Banners!)

    private func fetchTVMazeShow(parsed: ParsedMediaFilename) async throws -> FetchResult? {
        let queries = [parsed.title] + parsed.fallbackTitles
        var showID: Int?

        for q in queries where !q.isEmpty {
            var comps = URLComponents(string: "https://api.tvmaze.com/search/shows")!
            comps.queryItems = [URLQueryItem(name: "q", value: q)]
            guard let url = comps.url else { continue }
            let (data, _) = try await session.data(from: url)
            let hits = (try? JSONDecoder().decode([TVMazeSearchHit].self, from: data)) ?? []
            if let best = hits.first {
                showID = best.show.id
                break
            }
        }

        guard let showID,
              let url = URL(string: "https://api.tvmaze.com/shows/\(showID)?embed[]=episodes&embed[]=cast&embed[]=images") else {
            return nil
        }

        let (data, _) = try await session.data(from: url)
        guard let detail = try? JSONDecoder().decode(TVMazeShowDetail.self, from: data) else { return nil }

        let metaID = "tvmaze:tv:\(showID)"
        let posterURL = detail.image?.original ?? detail.image?.medium
        let bgURL = detail.embedded?.images?.first(where: { $0.type == "background" })?.resolutions?.original?.url
            ?? detail.embedded?.images?.first(where: { $0.type == "banner" })?.resolutions?.original?.url
            ?? posterURL

        let posterLocal = await downloadImage(urlString: posterURL, bucket: "posters", key: "\(metaID)_poster")
        let backdropLocal = await downloadImage(urlString: bgURL, bucket: "backdrops", key: "\(metaID)_backdrop")

        var episodeRecords: [MediaEpisodeRecord] = []
        let targetSeason = parsed.seasonNumber ?? 1
        let rawEpisodes = detail.embedded?.episodes ?? []
        let seasonsCount = Set(rawEpisodes.map(\.season)).count

        for ep in rawEpisodes {
            // Pre-cache stills for the user's current season so browsing is instant offline!
            let stillURL = (ep.season == targetSeason) ? (ep.image?.original ?? ep.image?.medium) : nil
            let stillLocal = stillURL != nil
                ? await downloadImage(urlString: stillURL, bucket: "stills", key: "\(metaID)_s\(ep.season)e\(ep.number)")
                : nil
            episodeRecords.append(
                MediaEpisodeRecord(
                    metadataID: metaID,
                    seasonNumber: ep.season,
                    episodeNumber: ep.number,
                    title: ep.name,
                    overview: stripHTML(ep.summary ?? ""),
                    airDate: ep.airdate,
                    runtimeMinutes: ep.runtime,
                    rating: ep.rating?.average,
                    stillLocalPath: stillLocal
                )
            )
        }

        var castRecords: [MediaCastRecord] = []
        for (idx, member) in (detail.embedded?.cast ?? []).prefix(16).enumerated() {
            let portraitURL = member.person.image?.medium ?? member.person.image?.original
            let portraitLocal = await downloadImage(urlString: portraitURL, bucket: "cast", key: "tvmaze_p_\(member.person.id)")
            castRecords.append(
                MediaCastRecord(
                    metadataID: metaID,
                    name: member.person.name,
                    role: member.character.name,
                    isCrew: false,
                    profileLocalPath: portraitLocal,
                    sortOrder: idx
                )
            )
        }

        let year = detail.premiered.flatMap { Int($0.prefix(4)) }
        let ratingPct = detail.rating?.average.map { Int(($0 * 10).rounded()) }

        let record = MediaMetadataRecord(
            id: metaID,
            kind: .tvShow,
            provider: .tvmaze,
            externalID: String(showID),
            status: .matched,
            title: detail.name,
            originalTitle: detail.name,
            overview: stripHTML(detail.summary ?? ""),
            year: year,
            releaseDate: detail.premiered,
            runtimeMinutes: detail.averageRuntime ?? detail.runtime,
            genres: detail.genres ?? [],
            tmdbRating: ratingPct,
            posterLocalPath: posterLocal,
            backdropLocalPath: backdropLocal,
            totalSeasons: max(1, seasonsCount),
            totalEpisodes: rawEpisodes.count
        )
        return FetchResult(record: record, episodes: episodeRecords, cast: castRecords)
    }

    // MARK: - iTunes Search (100% Free, Zero API Key — Movies Out-of-the-Box!)

    private func fetchITunesMovie(item: MediaItem, parsed: ParsedMediaFilename) async throws -> FetchResult? {
        let queries = [parsed.title] + parsed.fallbackTitles
        var chosen: ITunesMovieResult?

        for q in queries where !q.isEmpty {
            var comps = URLComponents(string: "https://itunes.apple.com/search")!
            comps.queryItems = [
                URLQueryItem(name: "term", value: q),
                URLQueryItem(name: "entity", value: "movie"),
                URLQueryItem(name: "limit", value: "8")
            ]
            guard let url = comps.url else { continue }
            let (data, _) = try await session.data(from: url)
            let decoded = try? JSONDecoder().decode(ITunesSearchResponse.self, from: data)
            let results = decoded?.results ?? []
            if let year = parsed.year,
               let exactYear = results.first(where: { $0.releaseDate?.hasPrefix(String(year)) == true }) {
                chosen = exactYear
                break
            }
            if let first = results.first {
                chosen = first
                break
            }
        }

        guard let movie = chosen else { return nil }
        let metaID = "itunes:movie:\(movie.trackId)"
        let hiResPoster = movie.artworkUrl100?
            .replacingOccurrences(of: "100x100bb", with: "600x900bb")
        let posterLocal = await downloadImage(urlString: hiResPoster, bucket: "posters", key: "\(metaID)_poster")

        let year = movie.releaseDate.flatMap { Int($0.prefix(4)) }
        let runtimeMin = movie.trackTimeMillis.map { max(1, $0 / 60_000) }

        var castRecords: [MediaCastRecord] = []
        if let director = movie.artistName, !director.isEmpty {
            castRecords.append(
                MediaCastRecord(metadataID: metaID, name: director, role: "Director", isCrew: true, sortOrder: 0)
            )
        }

        let record = MediaMetadataRecord(
            id: metaID,
            kind: .movie,
            provider: .itunes,
            externalID: String(movie.trackId),
            status: .matched,
            title: movie.trackName,
            originalTitle: movie.trackName,
            overview: movie.longDescription ?? movie.shortDescription ?? "",
            year: year,
            releaseDate: movie.releaseDate.map { String($0.prefix(10)) },
            runtimeMinutes: runtimeMin,
            certification: movie.contentAdvisoryRating,
            genres: movie.primaryGenreName.map { [$0] } ?? [],
            posterLocalPath: posterLocal,
            backdropLocalPath: nil
        )
        return FetchResult(record: record, episodes: [], cast: castRecords)
    }

    // MARK: - Optional OMDb Ratings Enrichment (IMDb + Rotten Tomatoes)

    private func fetchOMDbRatings(imdbID: String, apiKey: String) async -> (imdb: Double?, rottenTomatoes: Int?, audience: Int?) {
        var comps = URLComponents(string: "https://www.omdbapi.com/")!
        comps.queryItems = [
            URLQueryItem(name: "i", value: imdbID),
            URLQueryItem(name: "apikey", value: apiKey)
        ]
        guard let url = comps.url,
              let (data, _) = try? await session.data(from: url),
              let res = try? JSONDecoder().decode(OMDbResponse.self, from: data) else {
            return (nil, nil, nil)
        }
        let imdb = res.imdbRating.flatMap { Double($0) }
        var rt: Int?
        for r in res.ratings ?? [] where r.source.lowercased().contains("rotten") {
            let digits = r.value.filter(\.isNumber)
            rt = Int(digits)
        }
        let audience = res.metascore.flatMap { Int($0) }
        return (imdb, rt, audience)
    }

    // MARK: - Disk Image Cache (Downloaded Once, Zero Internet Thereafter!)

    private func downloadImage(urlString: String?, bucket: String, key: String) async -> String? {
        guard let urlString, !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        let ext = url.pathExtension.lowercased()
        let safeExt = ["jpg", "jpeg", "png", "webp"].contains(ext) ? ext : "jpg"
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24)
        let dir = cacheRootURL.appendingPathComponent(bucket, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("\(digest).\(safeExt)")

        if FileManager.default.fileExists(atPath: dest.path) {
            return dest.path
        }

        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.setValue("VyroPlayer/0.1 (macOS; offline-metadata-cache)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), data.count > 128 else {
                return nil
            }
            try data.write(to: dest, options: .atomic)
            return dest.path
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private func tmdbImageURL(_ path: String?, size: String) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return "https://image.tmdb.org/t/p/\(size)\(path)"
    }

    private func pickBestLogo(_ logos: [TMDBImageAsset]) -> String? {
        if let eng = logos.first(where: { $0.iso639_1 == "en" && $0.filePath.hasSuffix(".png") }) {
            return eng.filePath
        }
        return logos.first(where: { $0.iso639_1 == "en" })?.filePath ?? logos.first?.filePath
    }

    private func extractMovieCertification(_ releaseDates: TMDBReleaseDatesWrapper?) -> String? {
        guard let results = releaseDates?.results else { return nil }
        for region in ["US", "IN", "GB"] {
            if let entry = results.first(where: { $0.iso3166_1 == region }),
               let cert = entry.releaseDates.first(where: { !($0.certification ?? "").isEmpty })?.certification {
                return cert
            }
        }
        return nil
    }

    private func extractTVCertification(_ ratings: TMDBContentRatingsWrapper?) -> String? {
        guard let results = ratings?.results else { return nil }
        for region in ["US", "IN", "GB"] {
            if let cert = results.first(where: { $0.iso3166_1 == region })?.rating, !cert.isEmpty {
                return cert
            }
        }
        return results.first?.rating
    }

    private func stripHTML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
           .replacingOccurrences(of: "&amp;", with: "&")
           .replacingOccurrences(of: "&quot;", with: "\"")
           .replacingOccurrences(of: "&#39;", with: "'")
           .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - API DTOs

private struct TMDBSearchResponse: Decodable {
    let results: [TMDBSearchResult]
}

private struct TMDBSearchResult: Decodable {
    let id: Int
}

private struct TMDBGenre: Decodable {
    let name: String
}

private struct TMDBImageAsset: Decodable {
    let filePath: String
    let iso639_1: String?
    enum CodingKeys: String, CodingKey {
        case filePath = "file_path"
        case iso639_1 = "iso_639_1"
    }
}

private struct TMDBImagesWrapper: Decodable {
    let logos: [TMDBImageAsset]?
}

private struct TMDBCreditsWrapper: Decodable {
    let cast: [TMDBCastMember]?
    let crew: [TMDBCrewMember]?
}

private struct TMDBCastMember: Decodable {
    let id: Int?
    let name: String
    let character: String?
    let profilePath: String?
    enum CodingKeys: String, CodingKey {
        case id, name, character
        case profilePath = "profile_path"
    }
}

private struct TMDBCrewMember: Decodable {
    let id: Int?
    let name: String
    let job: String?
    let profilePath: String?
    enum CodingKeys: String, CodingKey {
        case id, name, job
        case profilePath = "profile_path"
    }
}

private struct TMDBExternalIDs: Decodable {
    let imdbID: String?
    enum CodingKeys: String, CodingKey {
        case imdbID = "imdb_id"
    }
}

private struct TMDBReleaseDatesWrapper: Decodable {
    let results: [TMDBReleaseDateRegion]
}

private struct TMDBReleaseDateRegion: Decodable {
    let iso3166_1: String
    let releaseDates: [TMDBReleaseDateItem]
    enum CodingKeys: String, CodingKey {
        case iso3166_1 = "iso_3166_1"
        case releaseDates = "release_dates"
    }
}

private struct TMDBReleaseDateItem: Decodable {
    let certification: String?
}

private struct TMDBContentRatingsWrapper: Decodable {
    let results: [TMDBContentRatingItem]
}

private struct TMDBContentRatingItem: Decodable {
    let iso3166_1: String
    let rating: String
    enum CodingKeys: String, CodingKey {
        case iso3166_1 = "iso_3166_1"
        case rating
    }
}

private struct TMDBMovieDetail: Decodable {
    let title: String
    let originalTitle: String?
    let tagline: String?
    let overview: String?
    let releaseDate: String?
    let runtime: Int?
    let voteAverage: Double?
    let posterPath: String?
    let backdropPath: String?
    let genres: [TMDBGenre]?
    let credits: TMDBCreditsWrapper?
    let images: TMDBImagesWrapper?
    let releaseDates: TMDBReleaseDatesWrapper?
    let externalIDs: TMDBExternalIDs?
    enum CodingKeys: String, CodingKey {
        case title, tagline, overview, runtime, genres, credits, images
        case originalTitle = "original_title"
        case releaseDate = "release_date"
        case voteAverage = "vote_average"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case releaseDates = "release_dates"
        case externalIDs = "external_ids"
    }
}

private struct TMDBTVDetail: Decodable {
    let name: String
    let originalName: String?
    let tagline: String?
    let overview: String?
    let firstAirDate: String?
    let episodeRunTime: [Int]?
    let voteAverage: Double?
    let posterPath: String?
    let backdropPath: String?
    let numberOfSeasons: Int?
    let numberOfEpisodes: Int?
    let genres: [TMDBGenre]?
    let createdBy: [TMDBCrewMember]?
    let credits: TMDBCreditsWrapper?
    let images: TMDBImagesWrapper?
    let contentRatings: TMDBContentRatingsWrapper?
    let externalIDs: TMDBExternalIDs?
    enum CodingKeys: String, CodingKey {
        case name, tagline, overview, genres, credits, images
        case originalName = "original_name"
        case firstAirDate = "first_air_date"
        case episodeRunTime = "episode_run_time"
        case voteAverage = "vote_average"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case numberOfSeasons = "number_of_seasons"
        case numberOfEpisodes = "number_of_episodes"
        case createdBy = "created_by"
        case contentRatings = "content_ratings"
        case externalIDs = "external_ids"
    }
}

private struct TMDBSeasonDetail: Decodable {
    let episodes: [TMDBEpisode]
}

private struct TMDBEpisode: Decodable {
    let seasonNumber: Int
    let episodeNumber: Int
    let name: String
    let overview: String?
    let airDate: String?
    let runtime: Int?
    let voteAverage: Double?
    let stillPath: String?
    enum CodingKeys: String, CodingKey {
        case name, overview, runtime
        case seasonNumber = "season_number"
        case episodeNumber = "episode_number"
        case airDate = "air_date"
        case voteAverage = "vote_average"
        case stillPath = "still_path"
    }
}

private struct TVMazeSearchHit: Decodable {
    let show: TVMazeShowRef
}

private struct TVMazeShowRef: Decodable {
    let id: Int
}

private struct TVMazeImageSet: Decodable {
    let medium: String?
    let original: String?
}

private struct TVMazeRating: Decodable {
    let average: Double?
}

private struct TVMazeShowDetail: Decodable {
    let id: Int
    let name: String
    let genres: [String]?
    let runtime: Int?
    let averageRuntime: Int?
    let premiered: String?
    let rating: TVMazeRating?
    let image: TVMazeImageSet?
    let summary: String?
    let embedded: TVMazeEmbedded?
    enum CodingKeys: String, CodingKey {
        case id, name, genres, runtime, averageRuntime, premiered, rating, image, summary
        case embedded = "_embedded"
    }
}

private struct TVMazeEmbedded: Decodable {
    let episodes: [TVMazeEpisode]?
    let cast: [TVMazeCastMember]?
    let images: [TVMazeGalleryImage]?
}

private struct TVMazeEpisode: Decodable {
    let name: String
    let season: Int
    let number: Int
    let airdate: String?
    let runtime: Int?
    let rating: TVMazeRating?
    let image: TVMazeImageSet?
    let summary: String?
}

private struct TVMazeCastMember: Decodable {
    let person: TVMazePerson
    let character: TVMazeCharacter
}

private struct TVMazePerson: Decodable {
    let id: Int
    let name: String
    let image: TVMazeImageSet?
}

private struct TVMazeCharacter: Decodable {
    let name: String
}

private struct TVMazeGalleryImage: Decodable {
    let type: String?
    let resolutions: TVMazeResolutions?
}

private struct TVMazeResolutions: Decodable {
    let original: TVMazeImageURL?
}

private struct TVMazeImageURL: Decodable {
    let url: String?
}

private struct ITunesSearchResponse: Decodable {
    let results: [ITunesMovieResult]
}

private struct ITunesMovieResult: Decodable {
    let trackId: Int
    let trackName: String
    let artistName: String?
    let releaseDate: String?
    let trackTimeMillis: Int?
    let contentAdvisoryRating: String?
    let primaryGenreName: String?
    let longDescription: String?
    let shortDescription: String?
    let artworkUrl100: String?
}

private struct OMDbResponse: Decodable {
    let imdbRating: String?
    let metascore: String?
    let ratings: [OMDbRatingItem]?
    enum CodingKeys: String, CodingKey {
        case imdbRating
        case metascore = "Metascore"
        case ratings = "Ratings"
    }
}

private struct OMDbRatingItem: Decodable {
    let source: String
    let value: String
    enum CodingKeys: String, CodingKey {
        case source = "Source"
        case value = "Value"
    }
}

private struct IMDbSuggestionResponse: Decodable {
    let d: [IMDbSuggestionItem]?
}

private struct IMDbSuggestionItem: Decodable {
    let id: String
    let l: String?
    let qid: String?
    let y: Int?
    let i: IMDbSuggestionImage?
}

private struct IMDbSuggestionImage: Decodable {
    let imageUrl: String?
}

private struct CinemetaEnvelope: Decodable {
    let meta: CinemetaMeta
}

private struct CinemetaMeta: Decodable {
    let name: String
    let year: String?
    let released: String?
    let runtime: String?
    let description: String?
    let imdbRating: String?
    let genre: [String]?
    let genres: [String]?
    let director: [String]?
    let cast: [String]?
    let poster: String?
    let background: String?
    let logo: String?
}

private struct TVMazePersonSearchHit: Decodable {
    let person: TVMazePerson
}

private struct WikidataSPARQLResponse: Decodable {
    let results: WikidataSPARQLResults
}

private struct WikidataSPARQLResults: Decodable {
    let bindings: [WikidataSPARQLBinding]
}

private struct WikidataSPARQLBinding: Decodable {
    let personLabel: WikidataValue?
    let isDir: WikidataValue?
    let charLabel: WikidataValue?
    let img: WikidataValue?
}

private struct WikidataValue: Decodable {
    let value: String
}
