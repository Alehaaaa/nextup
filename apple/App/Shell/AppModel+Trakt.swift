import Foundation
import NextupKit

/// A title paused on Trakt, with where it was left.
struct TraktPausedEntry: Identifiable, Hashable {
    var item: MediaItem
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
    /// 0…1
    var progress: Double
    /// The next episode of a show from the watched history, not a paused one.
    var upNext = false
    /// When it was paused, or last watched.
    var date: Date?
    var id: String { item.id }

    var caption: String {
        var parts: [String] = []
        if upNext { parts.append("Next") }
        if let season, let episode {
            parts.append(Episode.formatLine(season: season, episode: episode, title: episodeTitle))
        }
        if !upNext { parts.append("\(Int(progress * 100))% watched") }
        return parts.joined(separator: " · ")
    }
}

/// An upcoming episode from the Trakt calendar.
struct CalendarItem: Identifiable, Hashable {
    var item: MediaItem
    var season: Int
    var episode: Int
    var episodeTitle: String?
    var airDate: Date?
    var id: String { item.playbackKey(season: season, episode: episode) }

    var caption: String {
        var parts = [Episode.formatCode(season: season, episode: episode)]
        if let airDate {
            let calendar = Calendar.current
            if calendar.isDateInToday(airDate) { parts.append("Today") }
            else if calendar.isDateInTomorrow(airDate) { parts.append("Tomorrow") }
            else { parts.append(airDate.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) }
        }
        return parts.joined(separator: " · ")
    }
}

extension AppModel {
    /// Episodes of followed shows airing in the next two weeks, soonest first. Only the next
    /// episode of each show is kept.
    func traktCalendar() async throws -> [CalendarItem] {
        guard trakt.isSignedIn else { return [] }
        var seen = Set<String>()
        var items: [CalendarItem] = try await trakt.calendar()
            .sorted { ($0.first_aired ?? .distantFuture) < ($1.first_aired ?? .distantFuture) }
            .compactMap { entry in
                let show = MediaItem(kind: .series, tmdbID: entry.show.ids.tmdb, imdbID: entry.show.ids.imdb,
                                     title: entry.show.title, year: entry.show.year)
                guard seen.insert(show.id).inserted else { return nil }
                return CalendarItem(item: show, season: entry.episode.season, episode: entry.episode.number,
                                    episodeTitle: entry.episode.title, airDate: entry.first_aired)
            }
        let withArt = await tmdb.withArtwork(items.map(\.item))
        for index in items.indices { items[index].item = withArt[index] }
        return items
    }

    /// The Trakt watchlist as titles, newest additions first (Trakt's order).
    func traktWatchlistItems() async throws -> [MediaItem] {
        guard trakt.isSignedIn else { return [] }
        let items: [MediaItem] = try await trakt.watchlist().compactMap { entry in
            let kind: MediaKind = entry.type == "movie" ? .movie : .series
            guard let title = entry.movie ?? entry.show else { return nil }
            return MediaItem(kind: kind, tmdbID: title.ids.tmdb, imdbID: title.ids.imdb, title: title.title, year: title.year)
        }
        return await tmdb.withArtwork(items)
    }

    /// Trakt's Continue Watching: what is paused on any Trakt app, and the next episode of shows
    /// watched recently, newest first, one entry per title.
    func traktContinueWatching() async throws -> [TraktPausedEntry] {
        async let paused = traktPaused()
        async let upNext = traktUpNext()
        let pausedEntries = try await paused
        var byID: [String: TraktPausedEntry] = [:]
        for entry in pausedEntries + (await upNext) {
            if let existing = byID[entry.id], (existing.date ?? .distantPast) >= (entry.date ?? .distantPast) { continue }
            byID[entry.id] = entry
        }
        return byID.values.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Movies and episodes paused on Trakt, most recent first, one entry per title.
    func traktPaused() async throws -> [TraktPausedEntry] {
        guard trakt.isSignedIn else { return [] }
        var seen = Set<String>()
        var entries: [TraktPausedEntry] = try await trakt.playback()
            .sorted { ($0.paused_at ?? .distantPast) > ($1.paused_at ?? .distantPast) }
            .compactMap { entry -> TraktPausedEntry? in
                let item: MediaItem
                if let movie = entry.movie {
                    item = MediaItem(kind: .movie, tmdbID: movie.ids.tmdb, imdbID: movie.ids.imdb, title: movie.title, year: movie.year)
                } else if let show = entry.show {
                    item = MediaItem(kind: .series, tmdbID: show.ids.tmdb, imdbID: show.ids.imdb, title: show.title, year: show.year)
                } else {
                    return nil
                }
                guard seen.insert(item.id).inserted else { return nil }
                return TraktPausedEntry(item: item, season: entry.episode?.season, episode: entry.episode?.number,
                                        episodeTitle: entry.episode?.title, progress: entry.progress / 100, date: entry.paused_at)
            }
        let items = await tmdb.withArtwork(entries.map(\.item))
        for index in entries.indices { entries[index].item = items[index] }
        return entries
    }
}
