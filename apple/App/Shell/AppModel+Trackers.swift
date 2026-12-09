import Foundation
import NextupKit

extension AppModel {
    /// Tells every connected tracker (Trakt, Simkl, MDBList) about playback. Titles without
    /// IMDb or TMDB ids (live channels, unmatched cloud files) are skipped.
    func scrobble(_ action: TraktClient.ScrobbleAction, item: MediaItem, episode: (season: Int, number: Int)?, progress: Double,
                  trakt includeTrakt: Bool = true) {
        guard item.imdbID != nil || item.tmdbID != nil else { return }
        let trakt = self.trakt, simkl = self.simkl, mdblist = self.mdblist
        let season = episode?.season, number = episode?.number
        Task.detached {
            let episode = season.flatMap { s in number.map { (season: s, number: $0) } }
            if includeTrakt, trakt.isSignedIn {
                do { try await trakt.scrobble(action, item: item, episode: episode, progress: progress) }
                catch { Log.error("Trakt scrobble: \(Log.describe(error))", "trackers") }
            }
            if simkl.isSignedIn {
                do { try await simkl.scrobble(action, item: item, episode: episode, progress: progress) }
                catch { Log.error("Simkl scrobble: \(Log.describe(error))", "trackers") }
            }
            if mdblist.isConfigured {
                do { try await mdblist.scrobble(action, item: item, episode: episode, progress: progress) }
                catch { Log.error("MDBList scrobble: \(Log.describe(error))", "trackers") }
            }
        }
    }

    func simklLibrary(_ status: SimklClient.Status) async throws -> [MediaItem] {
        guard simkl.isSignedIn else { return [] }
        return await tmdb.withArtwork(try await simkl.library(status))
    }

    func mdblistWatchlist() async throws -> [MediaItem] {
        guard mdblist.isConfigured else { return [] }
        return await tmdb.withArtwork(try await mdblist.watchlist())
    }

    func mdblistPage(list id: Int, offset: Int) async throws -> BrowsePage {
        guard mdblist.isConfigured else { return BrowsePage(items: [], hasMore: false) }
        var page = try await mdblist.listItems(id: id, offset: offset)
        page.items = await tmdb.withArtwork(page.items)
        return page
    }

    /// One page of a Simkl, MDBList or Trakt source. `served` is how many titles were already
    /// shown; `page` counts from 1 (Trakt pages by number).
    func trackerPage(_ source: BrowseSource, served: Int, page: Int = 1) async throws -> BrowsePage {
        switch source {
        case .traktChart(let chart, let kind):
            var result = try await trakt.chart(chart, kind: kind, page: page)
            result.items = await tmdb.withArtwork(hidingWatched(result.items))
            return result
        case .traktLibrary(let library):
            guard trakt.isSignedIn else { return BrowsePage(items: [], hasMore: false) }
            var result = try await trakt.library(library, page: page)
            if library == .recommendations { result.items = hidingWatched(result.items) }
            result.items = await tmdb.withArtwork(result.items)
            return result
        case .traktList(let list):
            var result = try await trakt.listItems(list, page: page)
            result.items = await tmdb.withArtwork(result.items)
            return result
        case .traktRelated(let seed):
            guard page == 1 else { return BrowsePage(items: [], hasMore: false) }
            let related = try await trakt.related(to: seed, limit: 40)
            return BrowsePage(items: await tmdb.withArtwork(hidingWatched(related), limit: 40), hasMore: false)
        case .simkl(let raw):
            guard served == 0, let status = SimklClient.Status(rawValue: raw) else { return BrowsePage(items: [], hasMore: false) }
            return BrowsePage(items: try await simklLibrary(status), hasMore: false)
        case .mdblistWatchlist:
            guard served == 0 else { return BrowsePage(items: [], hasMore: false) }
            return BrowsePage(items: try await mdblistWatchlist(), hasMore: false)
        case .mdblist(let id, _):
            return try await mdblistPage(list: id, offset: served)
        default:
            return BrowsePage(items: [], hasMore: false)
        }
    }

    /// With "Hide Watched" on (Settings → Trakt), discovery leaves out watched movies and shows
    /// with any watched episode.
    func hidingWatched(_ items: [MediaItem]) -> [MediaItem] {
        guard preferences.hideWatchedInDiscovery else { return items }
        return items.filter { !isMovieWatched($0) && ($0.kind == .movie || watchedHistory.watchedEpisodes(of: $0).isEmpty) }
    }

    /// Your Trakt lists and liked lists (signed in), and popular public lists.
    func refreshTraktLists() async {
        async let popular = try? trakt.lists(.popular, limit: 15)
        if trakt.isSignedIn {
            async let mine = try? trakt.lists(.mine)
            async let liked = try? trakt.lists(.liked)
            let own = (await mine) ?? [], likes = (await liked) ?? []
            let ids = Set(own.map(\.id))
            traktLists = own + likes.filter { !ids.contains($0.id) }
        } else {
            traktLists = []
        }
        traktPopularLists = (await popular) ?? traktPopularLists
    }

    func refreshMDBListLists() async {
        guard mdblist.isConfigured else { mdblistLists = []; return }
        do { mdblistLists = try await mdblist.lists() }
        catch { Log.error("MDBList lists: \(Log.describe(error))", "trackers") }
    }
}

extension AppModel {
    /// Trakt's watchlist, Simkl's Plan to Watch and MDBList's watchlist together, fetched at once.
    /// A tracker that fails is left out rather than emptying the row.
    func trackerWatchlists() async -> [MediaItem] {
        let lists = await trackerWatchlistsByService()
        return Self.uniqued(WatchlistService.allCases.flatMap { lists[$0] ?? [] })
    }

    /// The same lists kept apart, for the Watchlist page's Service filter and the bookmark.
    /// Each one that loads is remembered in `remoteWatchlists`; one that fails keeps what it had.
    func trackerWatchlistsByService() async -> [WatchlistService: [MediaItem]] {
        async let trakt = try? await traktWatchlistItems()
        async let simkl = try? await simklLibrary(.plantowatch)
        async let mdb = try? await mdblistWatchlist()
        let loaded: [WatchlistService: [MediaItem]?] = [.trakt: await trakt, .simkl: await simkl, .mdblist: await mdb]
        let connected = Set(connectedWatchlistServices)
        var lists = remoteWatchlists.filter { connected.contains($0.key) }
        for (service, items) in loaded where connected.contains(service) {
            if let items { lists[service] = items }
        }
        remoteWatchlists = lists
        remoteWatchlistsLoaded = (Date(), accountsRevision)
        return lists
    }

    /// First copy of each title, matched by IMDb id, else TMDB id.
    static func uniqued(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { item in
            let keys = [item.imdbID.map { "imdb:\($0)" }, item.tmdbID.map { "tmdb:\(item.kind.rawValue):\($0)" }].compactMap { $0 }
            guard keys.allSatisfy({ !seen.contains($0) }) else { return false }
            keys.forEach { seen.insert($0) }
            return !keys.isEmpty || seen.insert(item.id).inserted
        }
    }
}
