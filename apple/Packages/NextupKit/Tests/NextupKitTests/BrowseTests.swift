import XCTest
@testable import NextupKit

final class BrowseTests: XCTestCase {
    private func item(_ title: String, year: Int? = nil, rating: Double? = nil, kind: MediaKind = .movie) -> MediaItem {
        MediaItem(kind: kind, title: title, year: year, rating: rating)
    }

    func testTitleSortIsStableAndPutsMissingLast() {
        let items = [item("b", year: 2001, rating: 7), item("A", year: nil, rating: 9), item("c", year: 2010, rating: nil),
                     item("d", year: 2001, rating: 7)]
        XCTAssertEqual(TitleSort.standard.apply(items).map(\.title), ["b", "A", "c", "d"])
        XCTAssertEqual(TitleSort.ratingHigh.apply(items).map(\.title), ["A", "b", "d", "c"])
        XCTAssertEqual(TitleSort.ratingLow.apply(items).map(\.title), ["b", "d", "A", "c"])
        XCTAssertEqual(TitleSort.newest.apply(items).map(\.title), ["c", "b", "d", "A"])
        XCTAssertEqual(TitleSort.oldest.apply(items).map(\.title), ["b", "d", "c", "A"])
        XCTAssertEqual(TitleSort.az.apply(items).map(\.title), ["A", "b", "c", "d"])
        XCTAssertEqual(TitleSort.za.apply(items).map(\.title), ["d", "c", "b", "A"])
    }

    func testKindFilter() {
        XCTAssertTrue(KindFilter.all.includes(.series))
        XCTAssertTrue(KindFilter.movies.includes(.movie))
        XCTAssertFalse(KindFilter.movies.includes(.series))
        XCTAssertTrue(KindFilter.shows.includes(.series))
    }

    func testDiscoverRequest() {
        var filter = DiscoverFilter(kind: .series, sort: .rating, genreID: 18, language: "ko", shortRuntime: true, networkID: 213)
        var request = filter.request(page: 2)
        XCTAssertEqual(request.path, "/discover/tv")
        XCTAssertEqual(request.query["page"], "2")
        XCTAssertEqual(request.query["sort_by"], "vote_average.desc")
        XCTAssertEqual(request.query["with_genres"], "18")
        XCTAssertEqual(request.query["with_original_language"], "ko")
        XCTAssertEqual(request.query["with_networks"], "213")
        XCTAssertNil(request.query["with_runtime.lte"], "runtime filter is for movies only")

        filter = DiscoverFilter(kind: .movie, sort: .newest, shortRuntime: true, companyID: 420)
        request = filter.request(page: 1, today: TMDBClient.dateFormatter.date(from: "2026-12-01")!)
        XCTAssertEqual(request.path, "/discover/movie")
        XCTAssertEqual(request.query["sort_by"], "primary_release_date.desc")
        XCTAssertEqual(request.query["primary_release_date.lte"], "2026-12-01")
        XCTAssertEqual(request.query["with_runtime.lte"], "120")
        XCTAssertEqual(request.query["with_companies"], "420")
        XCTAssertNil(request.query["with_networks"])
    }

    func testMergeCreditsLeadsWithMainDepartmentAndPutsAppearancesLast() {
        func entry(_ id: Int, _ name: String, _ role: String, _ department: String, votes: Int, genres: [Int] = [],
                   type: String = "movie") -> TMDBClient.KnownForEntry {
            let title = TMDBClient.Title(id: id, media_type: type, title: name, name: nil, overview: nil, poster_path: nil,
                                         backdrop_path: nil, release_date: "2001-01-01", first_air_date: nil, vote_average: nil)
            return TMDBClient.KnownForEntry(title: title, role: role, department: department, voteCount: votes,
                                            genreIDs: genres, popularity: Double(votes))
        }
        let credits = TMDBClient.mergeCredits([
            entry(1, "Tonight", "Self - Guest", "Acting", votes: 9000, type: "tv"),
            entry(2, "Talk", "Guest", "Acting", votes: 8000, genres: [10767], type: "tv"),
            entry(3, "Small Film", "Director", "Directing", votes: 10),
            entry(4, "Big Film", "Director", "Directing", votes: 5000),
            entry(4, "Big Film", "Writer", "Writing", votes: 5000),
            entry(4, "Big Film", "Director", "Directing", votes: 5000),
            entry(5, "Produced", "Producer", "Production", votes: 7000),
            entry(6, "", "Writer", "Writing", votes: 99),
        ], department: "Directing")
        XCTAssertEqual(credits.map(\.item.title), ["Big Film", "Small Film", "Produced", "Tonight", "Talk"])
        XCTAssertEqual(credits.first?.role, "Director, Writer")
    }

    private func credit(_ id: Int, _ name: String, _ role: String, _ department: String = "Acting", votes: Int,
                        genres: [Int] = [], tv: Bool = false, episodes: Int? = nil, order: Int? = nil,
                        cast: Bool = false) -> TMDBClient.KnownForEntry {
        let title = TMDBClient.Title(id: id, media_type: tv ? "tv" : "movie", title: tv ? nil : name, name: tv ? name : nil,
                                     overview: nil, poster_path: nil, backdrop_path: nil,
                                     release_date: tv ? nil : "2001-01-01", first_air_date: tv ? "2001-01-01" : nil, vote_average: nil)
        return TMDBClient.KnownForEntry(title: title, role: role, department: department, voteCount: votes, genreIDs: genres,
                                        popularity: Double(votes), episodeCount: episodes, order: order, isCast: cast)
    }

    /// Nathan Fielder: famous for the shows he made and stars in, not his one-off voice and bit parts.
    func testKnownForNathanFielder() {
        let entries: [TMDBClient.KnownForEntry] = [
            credit(60625, "Rick and Morty", "Kyle (voice)", votes: 10000, tv: true, episodes: 1, cast: true),
            credit(456, "The Simpsons", "Doug Blattner (voice)", votes: 9000, tv: true, episodes: 1, cast: true),
            credit(371638, "The Disaster Artist", "Kyle Vogt / 'Peter'", votes: 5000, order: 14, cast: true),
            credit(32726, "Bob's Burgers", "Kevin (voice)", votes: 2000, tv: true, episodes: 3, cast: true),
            credit(59941, "The Tonight Show Starring Jimmy Fallon", "Self - Guest", votes: 1500, genres: [10767], tv: true, episodes: 2, cast: true),
            credit(47236, "Nathan for You", "Self", votes: 300, genres: [35, 10764], tv: true, episodes: 32, cast: true),
            credit(47236, "Nathan for You", "Creator", "Creator", votes: 300, genres: [35, 10764], tv: true),
            credit(47236, "Nathan for You", "Executive Producer", "Production", votes: 300, genres: [35, 10764], tv: true, episodes: 32),
            credit(118556, "The Rehearsal", "Self", votes: 250, genres: [35, 10764], tv: true, episodes: 12, cast: true),
            credit(118556, "The Rehearsal", "Creator", "Creator", votes: 250, genres: [35, 10764], tv: true),
            credit(155537, "The Curse", "Asher Siegel", votes: 200, genres: [35, 18], tv: true, episodes: 10, cast: true),
            credit(155537, "The Curse", "Creator", "Creator", votes: 200, genres: [35, 18], tv: true),
            credit(89393, "How To with John Wilson", "Executive Producer", "Production", votes: 150, tv: true, episodes: 18),
            credit(1, "Some Film", "Director", "Directing", votes: 20),
        ]
        let known = TMDBClient.knownFor(entries, department: "Acting", famous: [47236, 155537, 118556])
        XCTAssertEqual(known.map(\.item.title), ["Nathan for You", "The Curse", "The Rehearsal", "Some Film", "How To with John Wilson"])
        XCTAssertEqual(known.first?.role, "Self, Creator, Executive Producer")
    }

    func testKnownForLeadsWithAuthoredWorkAndLeadRoles() {
        let known = TMDBClient.knownFor([
            credit(1, "Blockbuster", "Henchman", votes: 30000, order: 12, cast: true),
            credit(2, "Lead Film", "Hero", votes: 4000, order: 0, cast: true),
            credit(3, "Supporting Film", "Friend", votes: 9000, order: 4, cast: true),
            credit(4, "Late Show", "Self - Host", votes: 800, genres: [10767], tv: true, episodes: 900, cast: true),
            credit(5, "One Episode", "Director", "Directing", votes: 9999, tv: true, episodes: 1),
        ], department: "Acting")
        XCTAssertEqual(known.map(\.item.title), ["Lead Film", "Late Show", "Supporting Film"])
    }

    func testHomeArrangement() {
        let ids = ["cw", "top10", "addon:a", "addon:b", "new"]
        XCTAssertEqual(HomeArrangement.arrange(ids, order: []), ids)
        XCTAssertEqual(HomeArrangement.arrange(ids, order: ["addon:b", "cw", "gone"]), ["addon:b", "cw", "top10", "addon:a", "new"])
        XCTAssertEqual(HomeArrangement.save(["b", "a"], previous: ["a", "x", "b"]), ["b", "a", "x"])
    }

    func testCatalogGenreOptions() throws {
        let json = """
        {"type":"movie","id":"top","name":"Top","extra":[{"name":"genre","options":["Action","Drama"],"isRequired":true},{"name":"skip"}]}
        """
        let catalog = try JSONDecoder().decode(AddonManifest.Catalog.self, from: Data(json.utf8))
        XCTAssertEqual(catalog.genreOptions, ["Action", "Drama"])
        XCTAssertTrue(catalog.supportsSkip)
        XCTAssertTrue(catalog.isBrowsable)
        XCTAssertEqual(catalog.requiredGenre, "Action")
    }
}
