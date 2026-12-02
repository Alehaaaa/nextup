import XCTest
@testable import NextupKit

final class TrackerTests: XCTestCase {
    func testSimklLibraryItem() throws {
        let json = #"{"shows":[{"show":{"title":"Severance","year":2022,"ids":{"imdb":"tt11280740","tmdb":"95396","simkl":1}}}],"movies":[{"movie":{"title":"No Ids","ids":{}}}]}"#
        let library = try JSONDecoder().decode(SimklClient.Library.self, from: Data(json.utf8))
        let items = ((library.movies ?? []) + (library.shows ?? [])).compactMap(SimklClient.item)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .series)
        XCTAssertEqual(items[0].tmdbID, 95396)
    }

    func testMDBListItems() throws {
        let json = #"{"movies":[{"id":693134,"imdb_id":"tt15239678","title":"Dune: Part Two","release_year":2024,"mediatype":"movie"}],"shows":[{"id":95396,"imdb_id":"tt11280740","title":"Severance","release_year":2022,"mediatype":"show"}]}"#
        let items = MDBListClient.items(try JSONDecoder().decode(MDBListClient.Items.self, from: Data(json.utf8)))
        XCTAssertEqual(items.map(\.kind), [.movie, .series])
        XCTAssertEqual(items[0].tmdbID, 693134)
    }

    func testEpisodeScrobblePayloads() {
        let show = MediaItem(kind: .series, tmdbID: 1, imdbID: "tt1", title: "Show")
        let simkl = SimklClient.scrobblePayload(item: show, episode: (2, 3), progress: 45.678)
        XCTAssertEqual(simkl["progress"] as? Double, 45.68)
        XCTAssertEqual((simkl["episode"] as? [String: Any])?["number"] as? Int, 3)
        let mdb = MDBListClient.scrobblePayload(item: show, episode: (2, 3), progress: 101)
        XCTAssertEqual(mdb["progress"] as? Double, 100)
        XCTAssertEqual((mdb["show"] as? [String: Any])?["episode"] as? Int, 3)
    }
}
