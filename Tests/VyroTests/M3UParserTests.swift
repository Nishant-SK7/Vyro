import VyroMediaLibrary
import XCTest

final class M3UParserTests: XCTestCase {
    func testParseAndSerializeRoundTrip() {
        let sample = """
        #EXTM3U
        #EXTINF:125,First Clip
        /Movies/first.mkv
        #EXTINF:-1,Stream Channel
        https://example.com/live.m3u8
        """
        let parsed = M3UParser.parse(sample)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0], M3UEntry(title: "First Clip", location: "/Movies/first.mkv", duration: 125))
        XCTAssertEqual(parsed[1], M3UEntry(title: "Stream Channel", location: "https://example.com/live.m3u8", duration: -1))

        let roundTrip = M3UParser.parse(M3UParser.serialize(parsed))
        XCTAssertEqual(roundTrip, parsed)
    }

    func testCategorizationAndTitleCleanup() {
        XCTAssertEqual(MediaLibraryService.categorize(path: "/Users/me/Anime/Show/ep1 [ABCD1234].mkv", fileName: "ep1 [ABCD1234].mkv"), .anime)
        XCTAssertEqual(MediaLibraryService.categorize(path: "/Users/me/TV/Show.S01E02.mkv", fileName: "Show.S01E02.mkv"), .tvShows)
        XCTAssertEqual(MediaLibraryService.categorize(path: "/Users/me/Movies/Dune.2021.mkv", fileName: "Dune.2021.mkv"), .films)

        let (title, year) = MediaLibraryService.parseDisplayTitleAndYear(from: "Spider-Man.Into.the.Spider-Verse.2018.2160p")
        XCTAssertEqual(title, "Spider-Man Into the Spider-Verse")
        XCTAssertEqual(year, "2018")
    }
}
