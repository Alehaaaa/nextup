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

    func testKnownForKeepsMainDepartmentAndDropsAppearances() {
        func entry(_ id: Int, _ name: String, _ role: String, _ department: String, votes: Int, genres: [Int] = [],
                   type: String = "movie") -> TMDBClient.KnownForEntry {
            let title = TMDBClient.Title(id: id, media_type: type, title: name, name: nil, overview: nil, poster_path: nil,
                                         backdrop_path: nil, release_date: "2001-01-01", first_air_date: nil, vote_average: nil)
            return TMDBClient.KnownForEntry(title: title, role: role, department: department, voteCount: votes, genreIDs: genres)
        }
        let known = TMDBClient.knownFor([
            entry(1, "Small", "Bob", "Acting", votes: 10),
            entry(2, "Big", "Alice", "Acting", votes: 5000),
            entry(3, "Late Show", "Himself", "Acting", votes: 9000, type: "tv"),
            entry(4, "Talk", "Guest", "Acting", votes: 8000, genres: [10767], type: "tv"),
            entry(5, "Directed", "Director", "Directing", votes: 99999),
            entry(2, "Big", "Alice (voice)", "Acting", votes: 5000),
        ], department: "Acting")
        XCTAssertEqual(known.map(\.item.title), ["Big", "Small"])
        XCTAssertEqual(known.first?.role, "Alice, Alice (voice)")

        let director = TMDBClient.knownFor([entry(5, "Directed", "Director", "Directing", votes: 1),
                                            entry(6, "Cameo", "Waiter", "Acting", votes: 100)], department: "Directing")
        XCTAssertEqual(director.map(\.item.title), ["Directed"])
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
