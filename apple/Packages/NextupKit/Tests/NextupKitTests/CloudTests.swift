import XCTest
@testable import NextupKit

final class CloudTests: XCTestCase {
    func testEpisodeRelease() {
        let release = ReleaseName("The.Bear.S02E05.1080p.WEB-DL.DDP5.1.H.264-NTb.mkv")
        XCTAssertEqual(release.title, "The Bear")
        XCTAssertEqual(release.season, 2)
        XCTAssertEqual(release.episode, 5)
    }

    func testMovieRelease() {
        let release = ReleaseName("Dune.Part.Two.2024.2160p.UHD.BluRay.x265.mkv")
        XCTAssertEqual(release.title, "Dune Part Two")
        XCTAssertEqual(release.year, 2024)
        XCTAssertNil(release.season)
    }

    func testSeasonPackFolder() {
        let release = ReleaseName("Severance (2022) Season 1 1080p")
        XCTAssertEqual(release.title, "Severance")
        XCTAssertEqual(release.year, 2022)
        XCTAssertEqual(release.season, 1)
    }

    func testTitleStartingWithYearKeepsIt() {
        XCTAssertEqual(ReleaseName("2012.2009.1080p.mkv").title, "2012")
    }
}
