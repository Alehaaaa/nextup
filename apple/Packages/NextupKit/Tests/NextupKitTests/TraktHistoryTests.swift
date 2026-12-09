import XCTest
@testable import NextupKit

final class TraktHistoryTests: XCTestCase {
    private let show = MediaItem(kind: .series, tmdbID: 1399, imdbID: "tt0944947", title: "Game of Thrones")
    private let movie = MediaItem(kind: .movie, tmdbID: 70160, imdbID: "tt1392170", title: "The Hunger Games")

    func testMatchesByEitherID() {
        var history = WatchedHistory()
        history.trakt.movies = [.init(item: movie, lastWatchedAt: nil)]
        history.trakt.shows = [.init(item: show, episodes: ["1:1", "1:2", "2:3"], lastWatchedAt: nil)]
        // Same title known only by its TMDB id (an addon or TMDB row).
        XCTAssertTrue(history.isMovieWatched(MediaItem(kind: .movie, tmdbID: 70160, title: "x")))
        XCTAssertFalse(history.isMovieWatched(MediaItem(kind: .series, tmdbID: 70160, title: "x")))
        XCTAssertTrue(history.isEpisodeWatched(MediaItem(kind: .series, imdbID: "tt0944947", title: "x"), season: 2, episode: 3))
        XCTAssertFalse(history.isEpisodeWatched(show, season: 2, episode: 1))
        XCTAssertEqual(history.furthestEpisode(of: show)?.season, 2)
        XCTAssertEqual(history.furthestEpisode(of: show)?.episode, 3)
    }

    func testMarkingUpdatesBothCopiesAndUnwatchingClears() {
        var history = WatchedHistory()
        history.set(true, item: show, episodes: [(season: 1, episode: 4)], alsoTrakt: true)
        XCTAssertTrue(history.isEpisodeWatched(show, season: 1, episode: 4))
        XCTAssertEqual(history.trakt.shows.first?.episodes, ["1:4"])
        history.set(false, item: show, episodes: [(season: 1, episode: 4)], alsoTrakt: true)
        XCTAssertFalse(history.isEpisodeWatched(show, season: 1, episode: 4))
        history.set(true, item: movie, alsoTrakt: false)
        XCTAssertTrue(history.isMovieWatched(movie))
        XCTAssertTrue(history.trakt.movies.isEmpty)
    }

    func testRecentlyWatchedIsNewestFirstAndUnique() {
        var history = WatchedHistory()
        history.trakt.movies = [.init(item: movie, lastWatchedAt: Date(timeIntervalSince1970: 100))]
        history.trakt.shows = [.init(item: show, episodes: [], lastWatchedAt: Date(timeIntervalSince1970: 200))]
        history.local.movies = [.init(item: movie, lastWatchedAt: Date(timeIntervalSince1970: 50))]
        let recent = history.recentlyWatched()
        XCTAssertEqual(recent.map(\.item.title), ["Game of Thrones", "The Hunger Games"])
    }

    func testDecodesWrappedAndBareListEntries() throws {
        let json = #"""
        [{"watchers": 10, "movie": {"title": "Dune", "year": 2021, "ids": {"trakt": 1, "imdb": "tt1160419", "tmdb": 438631}}},
         {"type": "episode", "episode": {"season": 1, "number": 1}, "show": {"title": "Lost", "ids": {"tmdb": 4607}}},
         {"type": "person", "person": {"name": "Somebody"}},
         {"title": "Arrival", "year": 2016, "ids": {"imdb": "tt2543164"}},
         {"title": null, "ids": {}}]
        """#
        let entries = try JSONDecoder().decode([Lenient<TraktListEntry>].self, from: Data(json.utf8))
        let items = entries.compactMap { $0.value?.item(bare: .movie) }
        XCTAssertEqual(items.map(\.title), ["Dune", "Lost", "Arrival"])
        XCTAssertEqual(items[1].kind, .series)
    }

    func testChartPathsAndTitles() {
        XCTAssertEqual(TraktChart.watched.path(.series), "/shows/watched/weekly")
        XCTAssertEqual(TraktChart.trending.path(.movie), "/movies/trending")
        XCTAssertFalse(TraktChart.boxoffice.supports(.series))
    }
}
