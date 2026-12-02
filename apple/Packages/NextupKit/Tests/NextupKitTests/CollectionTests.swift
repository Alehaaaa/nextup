import XCTest
@testable import NextupKit

final class CollectionTests: XCTestCase {
    func testNuvioFile() throws {
        let json = """
        [{"id":"c1","title":"Streaming","folders":[
          {"id":"f1","title":"Netflix","coverImageUrl":"https://x/n.png","tileShape":"POSTER",
           "catalogSources":[{"addonId":"org.cine","type":"movie","catalogId":"top","genre":"None"}],
           "sources":[{"provider":"tmdb","mediaType":"TV","tmdbSourceType":"NETWORK","tmdbId":213,"title":"Netflix Shows"}]}
        ]}]
        """
        let collections = try CollectionParser.parse(Data(json.utf8))
        XCTAssertEqual(collections.count, 1)
        let folder = try XCTUnwrap(collections.first?.folders.first)
        XCTAssertEqual(folder.shape, .portrait)
        XCTAssertEqual(folder.sources.count, 2)
        XCTAssertEqual(folder.sources[0].provider, "tmdb")
        XCTAssertEqual(folder.sources[0].kind, .series)
        XCTAssertNil(folder.sources[1].genre)
        XCTAssertEqual(folder.sources[1].addonID, "org.cine")
    }

    func testBareFolderList() throws {
        let json = #"[{"title":"Action","catalogSources":[{"addonId":"a","type":"movie","catalogId":"c"}]}]"#
        let collections = try CollectionParser.parse(Data(json.utf8))
        XCTAssertEqual(collections.first?.title, "Imported")
        XCTAssertEqual(collections.first?.folders.first?.title, "Action")
    }

    func testNotJSON() {
        XCTAssertThrowsError(try CollectionParser.parse(Data("nope".utf8)))
    }

    func testNetworkQuery() {
        let source = CollectionSource(provider: "tmdb", addonID: "tmdb", type: "series", catalogID: "x",
                                      tmdbSourceType: "NETWORK", tmdbID: 213, filters: ["withGenres": "18", "withCast": "5"])
        let request = TMDBClient.discoverQuery(source, page: 2, today: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(request.path, "/discover/tv")
        XCTAssertEqual(request.query["with_networks"], "213")
        XCTAssertEqual(request.query["with_genres"], "18")
        XCTAssertNil(request.query["with_cast"])
        XCTAssertEqual(request.query["first_air_date.lte"], "1970-01-01")
        XCTAssertEqual(request.query["page"], "2")
    }
}
