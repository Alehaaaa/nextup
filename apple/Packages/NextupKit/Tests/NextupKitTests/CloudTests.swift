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

final class TextDecodingTests: XCTestCase {
    func testMojibakeRepair() {
        XCTAssertEqual("CafÃ© Society".repairingMojibake, "Café Society")
        XCTAssertEqual("La Casa de Papel â€“ T1".repairingMojibake, "La Casa de Papel – T1")
        XCTAssertEqual("Ãlvaro".cleanedText.isEmpty, false)
        XCTAssertEqual("Plain Title".repairingMojibake, "Plain Title")
    }

    func testEntities() {
        XCTAssertEqual("Tom &amp; Jerry &#39;s &#x41;".decodingHTMLEntities, "Tom & Jerry 's A")
        XCTAssertEqual("AT&T".decodingHTMLEntities, "AT&T")
    }

    func testEncodings() {
        let latin = "Canción".data(using: .isoLatin1)!
        XCTAssertEqual(TextDecoding.string(from: latin), "Canción")
        var bom = Data([0xEF, 0xBB, 0xBF]); bom.append(Data("Niño".utf8))
        XCTAssertEqual(TextDecoding.string(from: bom), "Niño")
        var utf16 = Data([0xFF, 0xFE]); utf16.append("Ñu".data(using: .utf16LittleEndian)!)
        XCTAssertEqual(TextDecoding.string(from: utf16), "Ñu")
        XCTAssertEqual(String(data: TextDecoding.utf8(latin), encoding: .utf8), "Canción")
    }
}
