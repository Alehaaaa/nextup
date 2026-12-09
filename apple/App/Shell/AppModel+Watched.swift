import Foundation
import NextupKit

/// Watched status from the whole Trakt history (plus this device's), and Trakt's Up Next.
extension AppModel {
    func isMovieWatched(_ item: MediaItem) -> Bool {
        item.kind == .movie && watchedHistory.isMovieWatched(item)
    }

    /// Downloads Trakt's watched history again when it changed on any Trakt app. Checks at most
    /// once a minute unless forced; signed out, Trakt's copy is dropped.
    func refreshWatchedHistory(force: Bool = false) async {
        guard trakt.isSignedIn else {
            if watchedHistory.trakt != .init() || watchedHistory.traktActivity != nil {
                watchedHistory.trakt = .init()
                watchedHistory.traktActivity = nil
                upNextCache = nil
            }
            return
        }
        // Rows loading together share one check, and all wait for it.
        if let running = historyRefresh { await running.value; return }
        if !force, let checked = historyCheckedAt, Date().timeIntervalSince(checked) < 60 { return }
        historyCheckedAt = Date()
        let task = Task { await fetchWatchedHistory(force: force) }
        historyRefresh = task
        await task.value
        historyRefresh = nil
    }

    private func fetchWatchedHistory(force: Bool) async {
        do {
            let activity = try await trakt.watchedActivity()
            guard force || activity != watchedHistory.traktActivity else { return }
            let snapshot = try await trakt.watchedHistory()
            watchedHistory.trakt = snapshot
            watchedHistory.traktActivity = activity
            upNextCache = nil
            Log.info("Trakt history: \(snapshot.movies.count) movies, \(snapshot.shows.count) shows", "trakt")
        } catch {
            Log.error("Trakt history: \(Log.describe(error))", "trakt")
        }
    }

    /// Marks a movie, or episodes of a show, watched or unwatched here and on Trakt.
    func setWatched(_ watched: Bool, item: MediaItem, season: Int? = nil, episodes: [Int] = []) {
        let pairs = season.map { s in episodes.map { (season: s, episode: $0) } } ?? []
        watchedHistory.set(watched, item: item, episodes: pairs, alsoTrakt: trakt.isSignedIn)
        upNextCache = nil
        if watched, let season, let last = episodes.max() {
            // Continue Watching moves on to the episode after the last one marked.
            record(WatchProgress(item: item, season: season, episode: last, position: 1, duration: 1))
        } else if watched, item.kind == .movie {
            record(WatchProgress(item: item, position: 1, duration: 1))
        }
        guard trakt.isSignedIn, item.imdbID != nil || item.tmdbID != nil else { return }
        let trakt = self.trakt
        Task {
            do {
                try await trakt.setWatched(watched, item: item, season: season, episodes: episodes.isEmpty ? nil : episodes)
                historyCheckedAt = nil
            } catch {
                Log.error("Trakt history change: \(Log.describe(error))", "trakt")
            }
        }
    }

    /// Where to pick up a show from its watched history: the episode after the furthest one
    /// watched, moving to the next season when that one is over (`seasons` from TMDB, if known).
    func historyNextEpisode(of item: MediaItem, seasons: [SeasonSummary]) -> (season: Int, episode: Int)? {
        guard item.kind == .series, let last = watchedHistory.furthestEpisode(of: item) else { return nil }
        if let current = seasons.first(where: { $0.number == last.season }), current.episodeCount > 0, last.episode >= current.episodeCount {
            guard let next = seasons.map(\.number).filter({ $0 > last.season }).min() else { return nil }
            return (next, 1)
        }
        return (last.season, last.episode + 1)
    }

    /// Shows with an episode waiting, from Trakt's progress for the most recently watched shows
    /// (skipping the ones hidden from progress on Trakt). Worked out once per history change.
    func traktUpNext(limit: Int = 20) async -> [TraktPausedEntry] {
        guard trakt.isSignedIn else { return [] }
        await refreshWatchedHistory()
        let activity = watchedHistory.traktActivity ?? ""
        if let cache = upNextCache, cache.activity == activity { return cache.entries }
        let hidden = Set(((try? await trakt.hiddenProgressShows()) ?? []).flatMap(WatchedHistory.keys))
        let shows = watchedHistory.recentTraktShows(limit: limit + 10)
            .filter { Set(WatchedHistory.keys($0.item)).isDisjoint(with: hidden) }
            .prefix(limit)
        let trakt = self.trakt
        var found: [(Int, TraktPausedEntry)] = []
        await withTaskGroup(of: (Int, TraktPausedEntry?).self) { group in
            for (index, show) in shows.enumerated() {
                guard let id = show.traktID.map(String.init) ?? show.item.imdbID else { continue }
                group.addTask {
                    guard let progress = try? await trakt.progress(showID: id), let next = progress.next,
                          progress.completed < progress.aired else { return (index, nil) }
                    return (index, TraktPausedEntry(item: show.item, season: next.season, episode: next.number,
                                                    episodeTitle: next.title, progress: 0, upNext: true,
                                                    date: progress.lastWatchedAt ?? show.lastWatchedAt))
                }
            }
            for await (index, entry) in group { if let entry { found.append((index, entry)) } }
        }
        var entries = found.sorted { $0.0 < $1.0 }.map { $0.1 }
        let items = await tmdb.withArtwork(entries.map(\.item))
        for index in entries.indices { entries[index].item = items[index] }
        upNextCache = (activity, entries)
        return entries
    }

    /// Titles Trakt relates to a recently watched one, for the "Because You Watched" rows. `slot`
    /// picks a different watched title per row; the pick rotates every launch and refresh.
    func becauseYouWatched(slot: Int, refresh: Int) async -> (seed: MediaItem, items: [MediaItem])? {
        await refreshWatchedHistory()
        let seeds = watchedHistory.recentlyWatched(limit: 12).map(\.item).filter { $0.imdbID != nil }
        guard slot < seeds.count else { return nil }
        let seed = seeds[(becauseRotation + refresh + slot) % seeds.count]
        guard let related = try? await trakt.related(to: seed), !related.isEmpty else { return nil }
        let unseen = related.filter { !isMovieWatched($0) && watchedHistory.watchedEpisodes(of: $0).isEmpty }
        return (seed, await tmdb.withArtwork(unseen.isEmpty ? related : unseen))
    }

    /// Recently watched titles from the history, with "Watched yesterday" style captions.
    func recentlyWatchedEntries(limit: Int = 30) async -> [(item: MediaItem, caption: String)] {
        await refreshWatchedHistory()
        let recent = watchedHistory.recentlyWatched(limit: limit)
        let items = await tmdb.withArtwork(recent.map(\.item))
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return zip(items, recent).map { item, entry in
            let when = entry.at == .distantPast ? nil : formatter.localizedString(for: entry.at, relativeTo: Date())
            return (item: item, caption: when.map { "Watched \($0)" } ?? "Watched")
        }
    }
}
