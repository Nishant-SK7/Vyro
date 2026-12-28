import CoreServices
import VyroPermissions
import Foundation

/// Strictly permission-scoped local media scanner.
/// ONLY enumerates folders currently approved inside `FolderPermissionManager`.
@MainActor
public final class MediaLibraryService: ObservableObject {
    @Published public private(set) var items: [MediaItem] = []
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var lastScanDate: Date?

    private let permissionManager: FolderPermissionManager
    private var eventStream: FSEventStreamRef?

    public init(permissionManager: FolderPermissionManager) {
        self.permissionManager = permissionManager
    }

    deinit {
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            eventStream = nil
        }
    }

    public func rescan() {
        let roots = permissionManager.activeAllowedRoots
        guard !roots.isEmpty else {
            items = []
            stopWatching()
            return
        }

        isScanning = true
        restartWatching(roots: roots)

        Task.detached(priority: .userInitiated) {
            let sorted = Self.scanRoots(roots)

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.items = sorted
                self.isScanning = false
                self.lastScanDate = Date()
            }
        }
    }

    private nonisolated static func scanRoots(_ roots: [String]) -> [MediaItem] {
        var discovered: [MediaItem] = []
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .nameKey
        ]

        for rootPath in roots {
            let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                continue
            }

            while let next = enumerator.nextObject() {
                guard let fileURL = next as? URL else { continue }
                // Defense-in-depth: skip symlinks escaping the granted root.
                guard PathAccessValidator.isPath(fileURL, insideAllowedRoots: roots) else {
                    continue
                }
                let ext = fileURL.pathExtension.lowercased()
                guard MediaItem.supportedExtensions.contains(ext) else { continue }

                let values = try? fileURL.resourceValues(forKeys: keys)
                guard values?.isRegularFile == true else { continue }

                let canonical = PathAccessValidator.canonicalize(fileURL)
                let fileName = fileURL.lastPathComponent
                let parsed = FilenameParser.parse(fileName: fileName, folderName: fileURL.deletingLastPathComponent().lastPathComponent)
                let yearStr = parsed.year.map { String($0) }
                let category = Self.categorize(path: canonical, fileName: fileName, parsed: parsed)

                discovered.append(
                    MediaItem(
                        url: fileURL,
                        path: canonical,
                        fileName: fileName,
                        title: parsed.title,
                        year: yearStr,
                        folderPath: fileURL.deletingLastPathComponent().path,
                        fileSize: Int64(values?.fileSize ?? 0),
                        dateModified: values?.contentModificationDate ?? Date.distantPast,
                        category: category,
                        seasonNumber: parsed.seasonNumber,
                        episodeNumber: parsed.episodeNumber,
                        parsedResolution: parsed.resolution,
                        showKey: parsed.normalizedShowKey
                    )
                )
            }
        }

        // Deduplicate by canonical path in case nested folders are both granted.
        var seen = Set<String>()
        let unique = discovered.filter { seen.insert($0.path).inserted }
        return unique.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public func sortedItems(category: MediaCategory, sort: MediaSortOption, query: String) -> [MediaItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = items.filter { item in
            let matchesCategory = (category == .all || item.category == category)
            let matchesQuery = trimmed.isEmpty ||
                item.title.localizedCaseInsensitiveContains(trimmed) ||
                item.fileName.localizedCaseInsensitiveContains(trimmed)
            return matchesCategory && matchesQuery
        }

        switch sort {
        case .titleAsc:
            return filtered.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .dateAddedDesc, .dateModifiedDesc:
            return filtered.sorted { $0.dateModified > $1.dateModified }
        case .sizeDesc:
            return filtered.sorted { $0.fileSize > $1.fileSize }
        }
    }

    public func children(of folderURL: URL) -> (folders: [URL], videos: [MediaItem]) {
        guard permissionManager.hasFolderAccess(to: folderURL) else {
            return ([], [])
        }
        let fm = FileManager.default
        let roots = permissionManager.activeAllowedRoots
        guard let entries = try? fm.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [])
        }

        var folders: [URL] = []
        var videos: [MediaItem] = []

        for entry in entries {
            guard PathAccessValidator.isPath(entry, insideAllowedRoots: roots) else { continue }
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            if values?.isDirectory == true {
                folders.append(entry)
            } else if values?.isRegularFile == true,
                      MediaItem.supportedExtensions.contains(entry.pathExtension.lowercased()) {
                let canonical = PathAccessValidator.canonicalize(entry)
                let parsed = FilenameParser.parse(fileName: entry.lastPathComponent, folderName: folderURL.lastPathComponent)
                videos.append(
                    MediaItem(
                        url: entry,
                        path: canonical,
                        fileName: entry.lastPathComponent,
                        title: parsed.title,
                        year: parsed.year.map { String($0) },
                        folderPath: folderURL.path,
                        fileSize: Int64(values?.fileSize ?? 0),
                        dateModified: values?.contentModificationDate ?? Date.distantPast,
                        category: Self.categorize(path: canonical, fileName: entry.lastPathComponent, parsed: parsed),
                        seasonNumber: parsed.seasonNumber,
                        episodeNumber: parsed.episodeNumber,
                        parsedResolution: parsed.resolution,
                        showKey: parsed.normalizedShowKey
                    )
                )
            }
        }

        return (
            folders.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending },
            videos.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        )
    }

    // MARK: - FSEvents Live Watcher (Scoped Strictly to Allowed Roots)

    private func restartWatching(roots: [String]) {
        stopWatching()
        guard !roots.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let service = Unmanaged<MediaLibraryService>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in
                service.rescan()
            }
        }

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            roots as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.5,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
        self.eventStream = stream
    }

    public func stopWatching() {
        guard let stream = eventStream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        eventStream = nil
    }

    // MARK: - Smart Categorization & Title Cleanup

    public nonisolated static func categorize(path: String, fileName: String, parsed: ParsedMediaFilename? = nil) -> MediaCategory {
        let lowerPath = path.lowercased()
        let lowerName = fileName.lowercased()

        if lowerPath.contains("/anime/") ||
            lowerPath.contains("donghua") ||
            lowerName.range(of: "\\[[0-9a-f]{8}\\]", options: .regularExpression) != nil {
            return .anime
        }

        if parsed?.kind == .episode ||
            lowerPath.contains("/tv") ||
            lowerPath.contains("/series/") ||
            lowerPath.contains("/shows/") ||
            lowerName.range(of: "s\\d{1,2}e\\d{1,2}", options: .regularExpression) != nil ||
            lowerName.range(of: "\\b\\d{1,2}x\\d{2}\\b", options: .regularExpression) != nil {
            return .tvShows
        }

        if lowerPath.contains("/movies/") ||
            lowerPath.contains("/films/") ||
            parsed?.year != nil ||
            lowerName.range(of: "\\b(19|20)\\d{2}\\b", options: .regularExpression) != nil {
            return .films
        }

        return .other
    }

    public nonisolated static func parseDisplayTitleAndYear(from rawStem: String) -> (String, String?) {
        var cleaned = rawStem
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var year: String?
        if let regex = try? NSRegularExpression(pattern: "\\b((?:19|20)\\d{2})\\b"),
           let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
           let range = Range(match.range(at: 1), in: cleaned) {
            year = String(cleaned[range])
            let before = cleaned[..<range.lowerBound]
                .trimmingCharacters(in: CharacterSet(charactersIn: " (-.["))
            if !before.isEmpty {
                cleaned = before
            }
        }

        if cleaned.isEmpty {
            cleaned = rawStem
        }
        return (cleaned, year)
    }
}
