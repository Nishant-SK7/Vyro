import VyroPermissions
import Foundation
import XCTest

final class FolderPermissionTests: XCTestCase {
    func testStrictDirectoryBoundaryContainment() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vyro_perm_\(UUID().uuidString)")
        let movies = tmp.appendingPathComponent("Movies", isDirectory: true)
        let movies2 = tmp.appendingPathComponent("Movies2", isDirectory: true)
        let nested = movies.appendingPathComponent("SciFi/Dune.mkv")
        try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: movies2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let roots = [movies.path]
        XCTAssertTrue(PathAccessValidator.isPath(movies, insideAllowedRoots: roots))
        XCTAssertTrue(PathAccessValidator.isPath(nested, insideAllowedRoots: roots))
        XCTAssertFalse(PathAccessValidator.isPath(movies2, insideAllowedRoots: roots))
        XCTAssertFalse(PathAccessValidator.isPath(movies2.appendingPathComponent("clip.mp4"), insideAllowedRoots: roots))
    }

    func testParentTraversalAndSymlinkEscapeBlocked() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vyro_sym_\(UUID().uuidString)")
        let allowed = tmp.appendingPathComponent("Allowed", isDirectory: true)
        let secret = tmp.appendingPathComponent("Secret", isDirectory: true)
        let secretFile = secret.appendingPathComponent("private.mkv")
        let escapeLink = allowed.appendingPathComponent("escape.mkv")
        try FileManager.default.createDirectory(at: allowed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secret, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: secretFile)
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: secretFile)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let roots = [allowed.path]
        let traversal = allowed.appendingPathComponent("../Secret/private.mkv")
        XCTAssertFalse(PathAccessValidator.isPath(traversal, insideAllowedRoots: roots))
        XCTAssertFalse(PathAccessValidator.isPath(escapeLink, insideAllowedRoots: roots))
    }

    func testSingleFileTempGrantDoesNotExposeParent() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vyro_single_\(UUID().uuidString)")
        let file = tmp.appendingPathComponent("demo.mp4")
        let sibling = tmp.appendingPathComponent("other.mp4")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: file)
        try Data("b".utf8).write(to: sibling)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let canonicalFile = PathAccessValidator.canonicalize(file)
        XCTAssertTrue(PathAccessValidator.isSingleFile(file, matching: [canonicalFile]))
        XCTAssertFalse(PathAccessValidator.isSingleFile(sibling, matching: [canonicalFile]))
        XCTAssertFalse(PathAccessValidator.isPath(tmp, insideAllowedRoots: []))
    }
}
