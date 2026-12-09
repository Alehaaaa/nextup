import XCTest
@testable import NextupKit

final class RatingsTests: XCTestCase {
    func testOMDbParsesAllThreeScores() throws {
        let json = """
        {"imdbRating":"7.8","imdbVotes":"1,234,567","Metascore":"74","Response":"True",
         "Ratings":[{"Source":"Internet Movie Database","Value":"7.8/10"},
                    {"Source":"Rotten Tomatoes","Value":"93%"},
                    {"Source":"Metacritic","Value":"74/100"}]}
        """
        let response = try JSONDecoder().decode(OMDbClient.Response.self, from: Data(json.utf8))
        let ratings = OMDbClient.parse(response)
        XCTAssertEqual(ratings.first { $0.source == .imdb }?.display, "7.8")
        XCTAssertEqual(ratings.first { $0.source == .imdb }?.votes, 1_234_567)
        XCTAssertEqual(ratings.first { $0.source == .rottenTomatoes }?.score, 93)
        XCTAssertEqual(ratings.first { $0.source == .metacritic }?.display, "74")
        XCTAssertEqual(ratings.count, 3)
    }

    func testOMDbSeriesFallsBackToTopLevelScore() throws {
        let json = #"{"imdbRating":"9.5","imdbVotes":"2,000","Metascore":"N/A","Response":"True","Ratings":[]}"#
        let ratings = OMDbClient.parse(try JSONDecoder().decode(OMDbClient.Response.self, from: Data(json.utf8)))
        XCTAssertEqual(ratings.map(\.source), [.imdb])
        XCTAssertEqual(ratings.first?.score, 95)
    }

    func testMDBListMapsSources() throws {
        let json = """
        {"ratings":[{"source":"imdb","value":8.1,"score":81,"votes":100},
                    {"source":"tomatoes","value":91,"score":91},
                    {"source":"popcorn","value":85,"score":85},
                    {"source":"metacriticuser","value":7.9,"score":79},
                    {"source":"letterboxd","value":3.9,"score":78},
                    {"source":"rogerebert","value":3.5,"score":88},
                    {"source":"metacritic","value":null,"score":null}]}
        """
        let ratings = MDBListClient.parse(try JSONDecoder().decode(MDBListClient.RatingsResponse.self, from: Data(json.utf8)))
        XCTAssertEqual(Set(ratings.map(\.source)), [.imdb, .rottenTomatoes, .rottenTomatoesAudience, .metacriticUser, .letterboxd])
        XCTAssertEqual(ratings.first { $0.source == .rottenTomatoesAudience }?.display, "85%")
        XCTAssertEqual(ratings.first { $0.source == .letterboxd }?.display, "3.9")
    }

    func testArrangeFollowsOrderAndHidesDisabled() {
        let all = [Rating(source: .imdb, score: 80, display: "8"),
                   Rating(source: .metacritic, score: 70, display: "70"),
                   Rating(source: .rottenTomatoes, score: 90, display: "90%")]
        let shown = RatingsStore.arrange(all, order: [.metacritic, .rottenTomatoes, .imdb], enabled: [.metacritic, .imdb])
        XCTAssertEqual(shown.map(\.source), [.metacritic, .imdb])
    }

    func testOlderTitlesCacheLonger() {
        XCTAssertEqual(RatingsStore.maxAge(year: 1994), 7 * 24 * 3600)
        XCTAssertEqual(RatingsStore.maxAge(year: nil), 24 * 3600)
    }

    func testResponseCacheSharesAndServesFreshCopies() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = ResponseCache(directory: dir)
        let counter = Counter()
        for _ in 0..<3 {
            let data = try await cache.data("k", maxAge: 60) { await counter.bump(); return Data("x".utf8) }
            XCTAssertEqual(data, Data("x".utf8))
        }
        let fetches = await counter.value
        XCTAssertEqual(fetches, 1)
        // Stale copy when the network fails.
        let stale = try await cache.data("k", maxAge: 0) { throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(stale, Data("x".utf8))
        try? FileManager.default.removeItem(at: dir)
    }
}

private actor Counter {
    var value = 0
    func bump() { value += 1 }

    func testRottenTomatoesDesignations() throws {
        let json = #"{"ratings":[{"source":"tomatoes","value":92},{"source":"popcorn","value":95}],"keywords":[{"name":"certified-fresh"},"certified-hot"]}"#
        let ratings = MDBListClient.parse(try JSONDecoder().decode(MDBListClient.RatingsResponse.self, from: Data(json.utf8)))
        XCTAssertEqual(ratings.first { $0.source == .rottenTomatoes }?.certified, true)
        XCTAssertEqual(ratings.first { $0.source == .rottenTomatoesAudience }?.certified, true)

        let plain = #"{"ratings":[{"source":"tomatoes","value":92}]}"#
        let none = MDBListClient.parse(try JSONDecoder().decode(MDBListClient.RatingsResponse.self, from: Data(plain.utf8)))
        XCTAssertEqual(none.first?.certified, false, "a high score alone is not Certified Fresh")
    }
}
