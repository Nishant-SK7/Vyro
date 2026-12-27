import VyroMPVCore
import XCTest

final class SmartTrackSelectorTests: XCTestCase {
    private let selector = SmartTrackSelector()

    func testExternalSubtitleTakesPriority() {
        let tracks = [
            TrackInfo(id: 1, type: "video"),
            TrackInfo(id: 2, type: "audio", lang: "jpn"),
            TrackInfo(id: 3, type: "sub", lang: "eng", title: "Full Dialogue"),
            TrackInfo(id: 4, type: "sub", lang: "eng", title: "Custom", isExternal: true)
        ]
        let res = selector.selectTracks(
            tracks: tracks,
            path: "/Anime/Show/ep1.mkv",
            title: "[Group] Show - 01 [ABCD1234]",
            filename: "ep1.mkv"
        )
        XCTAssertEqual(res.subtitleTrackID, 4)
    }

    func testManualSubtitlesOffIsRespectedWhenSaved() {
        let tracks = [
            TrackInfo(id: 1, type: "video"),
            TrackInfo(id: 2, type: "audio", lang: "eng"),
            TrackInfo(id: 3, type: "sub", lang: "eng", title: "Full")
        ]
        let res = selector.selectTracks(
            tracks: tracks,
            path: "/Movies/Film.mkv",
            title: "Film",
            filename: "Film.mkv",
            hasSavedState: true,
            currentAudioID: 2,
            currentSubtitleID: 0
        )
        XCTAssertEqual(res.subtitleTrackID, 0)
        XCTAssertEqual(res.audioTrackID, 2)
    }

    func testSkipsSignsAndSongsForCleanEnglishMatch() {
        let tracks = [
            TrackInfo(id: 1, type: "video"),
            TrackInfo(id: 2, type: "audio", lang: "jpn"),
            TrackInfo(id: 3, type: "sub", lang: "eng", title: "Signs & Songs"),
            TrackInfo(id: 4, type: "sub", lang: "eng", title: "English")
        ]
        let res = selector.selectTracks(
            tracks: tracks,
            path: "/Anime/Test/01.mkv",
            title: "Test [1234ABCD]",
            filename: "01.mkv"
        )
        XCTAssertEqual(res.subtitleTrackID, 4)
    }

    func testAnimeDialoguePreferredInAnimeContext() {
        let tracks = [
            TrackInfo(id: 1, type: "video"),
            TrackInfo(id: 2, type: "audio", lang: "jpn"),
            TrackInfo(id: 3, type: "sub", lang: "eng", title: "Honorifics"),
            TrackInfo(id: 4, type: "sub", lang: "eng", title: "Full Dialogue")
        ]
        let res = selector.selectTracks(
            tracks: tracks,
            path: "/Anime/Show/01.mkv",
            title: "Show [DEADBEEF]",
            filename: "01.mkv"
        )
        XCTAssertEqual(res.subtitleTrackID, 4)
    }

    func testLiveActionOverridesAnimeDetection() {
        let tracks = [TrackInfo(id: 1, type: "video"), TrackInfo(id: 2, type: "audio", lang: "jpn")]
        XCTAssertFalse(
            selector.detectAnimeContext(
                path: "/Movies/Live Action Drama/ep1.mkv",
                title: "Live-Action [12345678]",
                filename: "ep1.mkv",
                tracks: tracks
            )
        )
    }
}
