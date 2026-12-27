import AppKit
import Foundation

public struct AllowedFolderRecord: Identifiable, Equatable, Codable {
    public let id: String
    public var displayName: String
    public var canonicalPath: String
    public var bookmarkData: Data
    public var addedAt: Date
    public var lastVerifiedAt: Date
    public var isAvailable: Bool
    public var needsReauthorization: Bool

    public init(
        id: String = UUID().uuidString,
        displayName: String,
        canonicalPath: String,
        bookmarkData: Data,
        addedAt: Date = Date(),
        lastVerifiedAt: Date = Date(),
        isAvailable: Bool = true,
        needsReauthorization: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.canonicalPath = canonicalPath
        self.bookmarkData = bookmarkData
        self.addedAt = addedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.isAvailable = isAvailable
        self.needsReauthorization = needsReauthorization
    }
}

/// Pure, testable path containment validator enforcing canonical symlink resolution
/// and strict directory component boundaries.
public struct PathAccessValidator: Sendable {
    public static func canonicalize(_ url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        if resolved.count > 1 && resolved.hasSuffix("/") {
            return String(resolved.dropLast())
        }
        return resolved
    }

    public static func isPath(_ candidateURL: URL, insideAllowedRoots allowedRoots: [String]) -> Bool {
        let candidate = canonicalize(candidateURL)
        for root in allowedRoots {
            let normalizedRoot = canonicalize(URL(fileURLWithPath: root))
            if normalizedRoot == "/" {
                return candidate.hasPrefix("/")
            }
            if candidate == normalizedRoot {
                return true
            }
            let prefix = normalizedRoot + "/"
            if candidate.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    public static func isSingleFile(_ candidateURL: URL, matching temporaryFiles: Set<String>) -> Bool {
        temporaryFiles.contains(canonicalize(candidateURL))
    }
}

public protocol AllowedFolderStore: AnyObject {
    func loadAllowedFolders() -> [AllowedFolderRecord]
    func saveAllowedFolder(_ record: AllowedFolderRecord)
    func deleteAllowedFolder(id: String)
}

/// Strict read-only folder permission controller backed by macOS Security-Scoped Bookmarks.
/// Never grants or scans any directory without explicit user approval via NSOpenPanel.
@MainActor
public final class FolderPermissionManager: ObservableObject {
    @Published public private(set) var allowedFolders: [AllowedFolderRecord] = []
    @Published public var pendingPermissionRequest: PermissionRequest?

    public struct PermissionRequest: Identifiable, Equatable {
        public let id = UUID()
        public let targetURL: URL
        public let reason: String
    }

    private var activeScopedURLs: [String: URL] = [:]
    private var temporarySingleFileURLs: Set<String> = []
    private var temporaryScopedHandles: [String: URL] = [:]
    private weak var store: AllowedFolderStore?

    public var onPermissionsChanged: (() -> Void)?

    public init(store: AllowedFolderStore? = nil) {
        self.store = store
        reloadFromStore()
    }

    public func attachStore(_ store: AllowedFolderStore) {
        self.store = store
        reloadFromStore()
    }

    public var activeAllowedRoots: [String] {
        allowedFolders
            .filter { $0.isAvailable && !$0.needsReauthorization }
            .map { $0.canonicalPath }
    }

    public func reloadFromStore() {
        stopAccessingAll()
        guard let store else {
            allowedFolders = []
            return
        }

        let records = store.loadAllowedFolders()
        var resolved: [AllowedFolderRecord] = []
        for var record in records {
            var isStale = false
            do {
                let url = try URL(
                    resolvingBookmarkData: record.bookmarkData,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                let started = url.startAccessingSecurityScopedResource()
                let canonical = PathAccessValidator.canonicalize(url)
                let exists = FileManager.default.fileExists(atPath: canonical)

                record.canonicalPath = canonical
                record.isAvailable = exists
                record.lastVerifiedAt = Date()

                if isStale {
                    if let refreshed = try? url.bookmarkData(
                        options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        record.bookmarkData = refreshed
                        record.needsReauthorization = false
                        store.saveAllowedFolder(record)
                    } else {
                        record.needsReauthorization = true
                    }
                } else {
                    record.needsReauthorization = false
                }

                if started || exists {
                    activeScopedURLs[record.id] = url
                }
            } catch {
                // In non-sandboxed dev builds, a folder created without sandbox entitlement may still
                // fail resolving withSecurityScope if moved/invalidated; mark clearly for re-auth.
                let exists = FileManager.default.fileExists(atPath: record.canonicalPath)
                record.isAvailable = exists
                record.needsReauthorization = !exists
            }
            resolved.append(record)
        }
        allowedFolders = resolved
    }

    /// Checks whether a directory or file can be accessed under current read-only grants.
    public func hasAccess(to url: URL) -> Bool {
        if PathAccessValidator.isPath(url, insideAllowedRoots: activeAllowedRoots) {
            return true
        }
        return PathAccessValidator.isSingleFile(url, matching: temporarySingleFileURLs)
    }

    /// Strictly checks whether a folder is inside an explicitly allowed root.
    public func hasFolderAccess(to url: URL) -> Bool {
        PathAccessValidator.isPath(url, insideAllowedRoots: activeAllowedRoots)
    }

    /// Grants temporary single-file access for Drag & Drop or Finder "Open With"
    /// without exposing or indexing the parent folder.
    public func grantTemporaryFileAccess(to url: URL) {
        let canonical = PathAccessValidator.canonicalize(url)
        _ = url.startAccessingSecurityScopedResource()
        temporarySingleFileURLs.insert(canonical)
        temporaryScopedHandles[canonical] = url
    }

    public func releaseTemporaryFileAccess(to url: URL) {
        let canonical = PathAccessValidator.canonicalize(url)
        temporarySingleFileURLs.remove(canonical)
        if let handle = temporaryScopedHandles.removeValue(forKey: canonical) {
            handle.stopAccessingSecurityScopedResource()
        }
    }

    /// Raises an in-app Permission Gate request when the user attempts to browse outside allowed roots.
    public func requestPermissionPrompt(for url: URL, reason: String = "Vyro only accesses folders you explicitly allow.") {
        pendingPermissionRequest = PermissionRequest(targetURL: url, reason: reason)
    }

    /// Opens NSOpenPanel so the user can explicitly select a folder for read-only access.
    @discardableResult
    public func promptAndGrantFolder(startingAt initialURL: URL? = nil) -> AllowedFolderRecord? {
        let panel = NSOpenPanel()
        panel.title = "Allow Folder Access (Read-Only)"
        panel.message = "Choose a folder Vyro is allowed to scan and play videos from. Vyro will never access other folders without asking."
        panel.prompt = "Allow Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if let initialURL {
            panel.directoryURL = initialURL
        }

        guard panel.runModal() == .OK, let selectedURL = panel.url else {
            return nil
        }
        return grantFolder(url: selectedURL)
    }

    @discardableResult
    public func grantFolder(url: URL) -> AllowedFolderRecord? {
        let canonical = PathAccessValidator.canonicalize(url)

        // Avoid duplicate roots.
        if let existing = allowedFolders.first(where: { $0.canonicalPath == canonical }) {
            return existing
        }

        let bookmark: Data
        do {
            bookmark = try url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            // Fallback empty bookmark for local unit/dev flows if system rejects security scope.
            guard let fallback = try? url.bookmarkData(
                options: [.suitableForBookmarkFile],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) else {
                return nil
            }
            bookmark = fallback
        }

        let started = url.startAccessingSecurityScopedResource()
        let record = AllowedFolderRecord(
            displayName: url.lastPathComponent.isEmpty ? canonical : url.lastPathComponent,
            canonicalPath: canonical,
            bookmarkData: bookmark,
            addedAt: Date(),
            lastVerifiedAt: Date(),
            isAvailable: true,
            needsReauthorization: false
        )

        if started || FileManager.default.fileExists(atPath: canonical) {
            activeScopedURLs[record.id] = url
        }

        store?.saveAllowedFolder(record)
        allowedFolders.append(record)
        pendingPermissionRequest = nil
        onPermissionsChanged?()
        return record
    }

    public func revokeFolder(id: String) {
        if let url = activeScopedURLs.removeValue(forKey: id) {
            url.stopAccessingSecurityScopedResource()
        }
        allowedFolders.removeAll { $0.id == id }
        store?.deleteAllowedFolder(id: id)
        onPermissionsChanged?()
    }

    public func stopAccessingAll() {
        for url in activeScopedURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedURLs.removeAll()
        for url in temporaryScopedHandles.values {
            url.stopAccessingSecurityScopedResource()
        }
        temporaryScopedHandles.removeAll()
    }

    deinit {
        for url in activeScopedURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
        for url in temporaryScopedHandles.values {
            url.stopAccessingSecurityScopedResource()
        }
    }
}
