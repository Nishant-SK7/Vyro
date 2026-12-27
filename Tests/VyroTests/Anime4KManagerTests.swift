import VyroMPVCore
import Foundation
import XCTest

final class Anime4KManagerTests: XCTestCase {
    func testOffModeReturnsEmptyChain() {
        let manager = Anime4KManager()
        XCTAssertEqual(manager.shaderChain(mode: .off, quality: .high), "")
    }

    func testAllModesAndQualitiesResolveToExistingShaders() {
        let manager = Anime4KManager()
        for mode in Anime4KManager.Mode.allCases where mode != .off {
            for quality in Anime4KManager.Quality.allCases {
                let chain = manager.shaderChain(mode: mode, quality: quality)
                XCTAssertFalse(chain.isEmpty, "Missing shaders for \(mode) \(quality) in \(manager.shaderDirectory.path)")
                let parts = chain.components(separatedBy: ":")
                XCTAssertTrue(parts.first?.hasSuffix("Anime4K_Clamp_Highlights.glsl") == true)
            }
        }
    }
}
