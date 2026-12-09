import SwiftUI
import NextupKit

/// One Home row. It loads its own titles (and further pages as you scroll sideways), and hides
/// itself when there is nothing to show.
struct HomeRowView: View {
    @Environment(AppModel.self) private var model
    let row: HomeRowSpec
    /// Bumped by pull to refresh.
    var refresh: Int

    /// Seeded from the model's cache, so a row scrolled out of the lazy stack and back (or
    /// reloaded) keeps its titles instead of blinking out while it fetches again.
    @State private var state = HomeRowState()
    @State private var isLoading = false

    /// What to draw: this view's state once loaded, else the cached copy. Reading the cache here,
    /// not only in `.task`, means the first frame after the row scrolls back in already has its
    /// titles, so it never collapses to nothing and shifts the rows below.
    private var current: HomeRowState {
        state.loadedKey == nil ? (model.homeRowCache[row.id] ?? state) : state
    }
    private var items: [MediaItem] { current.items }
    private var paused: [TraktPausedEntry] { current.paused }

    /// This device's progress and Trakt's (paused anywhere, or the next episode of a show watched
    /// elsewhere) by date, one card per title: whichever saw the title last wins.
    private var mergedContinueWatching: [MergedResume] {
        var byID: [String: (MergedResume, Date)] = [:]
        for entry in model.continueWatching() {
            byID[entry.item.id] = (MergedResume(item: entry.item, progress: entry.fraction, caption: Self.caption(for: entry), localID: entry.id),
                                   entry.updatedAt)
        }
        for entry in paused {
            let date = entry.date ?? .distantPast
            if let existing = byID[entry.item.id] {
                guard date > existing.1 else { continue }
                // Keep the local card's artwork and its Remove action.
                byID[entry.item.id] = (MergedResume(item: existing.0.item, progress: entry.progress, caption: entry.caption,
                                                    localID: existing.0.localID), date)
            } else {
                byID[entry.item.id] = (MergedResume(item: entry.item, progress: entry.progress, caption: entry.caption, localID: nil), date)
            }
        }
        return byID.values.sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    var body: some View {
        // A VStack, not a Group: an empty Group has no view to run `.task` on, so rows that
        // start empty would never load.
        VStack(alignment: .leading, spacing: 0) {
            switch row.kind {
            case .continueWatching(.none) where !paused.isEmpty:
                let merged = mergedContinueWatching
                if !merged.isEmpty {
                    rail(merged) { entry in
                        NavigationLink(value: entry.item) {
                            WideCard(item: entry.item, progress: entry.progress, caption: entry.caption)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if let local = entry.localID {
                                TitleContextMenu(item: entry.item) { model.removeFromContinueWatching(local) }
                            } else {
                                TitleContextMenu(item: entry.item)
                            }
                        }
                    }
                }
            case .continueWatching(let kind):
                let entries = model.continueWatching().filter { kind == nil || $0.item.kind == kind }
                if !entries.isEmpty {
                    rail(entries) { entry in
                        NavigationLink(value: entry.item) {
                            WideCard(item: entry.item, progress: entry.fraction, caption: Self.caption(for: entry))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TitleContextMenu(item: entry.item) { model.removeFromContinueWatching(entry.id) } }
                    }
                }
            case .traktPaused:
                if !paused.isEmpty {
                    rail(paused) { entry in
                        NavigationLink(value: entry.item) {
                            WideCard(item: entry.item, progress: entry.progress, caption: entry.caption)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TitleContextMenu(item: entry.item) }
                    }
                }
            case .traktCalendar:
                if !current.upcoming.isEmpty {
                    rail(current.upcoming) { entry in
                        NavigationLink(value: entry.item) {
                            WideCard(item: entry.item, caption: entry.caption)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TitleContextMenu(item: entry.item) }
                    }
                }
            case .top10:
                if !items.isEmpty {
                    rail(RankedItem.ranked(items.prefix(10))) { entry in
                        NavigationLink(value: entry.item) { Top10Card(item: entry.item, rank: entry.rank) }
                            .buttonStyle(.plain)
                            .contextMenu { TitleContextMenu(item: entry.item) }
                    }
                }
            case .watchlist(let kind):
                let list = model.watchlist.filter { $0.kind == kind }
                if !list.isEmpty { titles(list) }
            case .favorites:
                if !model.favorites.isEmpty { titles(model.favorites) }
            case .allWatchlists:
                // This device's list is read live, so adding or removing shows at once.
                // So are the trackers' lists once loaded, so the bookmark's changes show too.
                let remote = model.connectedWatchlistServices.flatMap { model.remoteWatchlists[$0] ?? [] }
                let merged = AppModel.uniqued(model.watchlist + (remote.isEmpty ? items : remote))
                if !merged.isEmpty { titles(merged) }
            case .traktWatchlist, .addon, .tmdb:
                if !items.isEmpty { titles(items, pages: true) }
            case .tracker:
                if !items.isEmpty {
                    switch row.look {
                    case .standard: titles(items, pages: true)
                    case .ranked:
                        rail(RankedItem.ranked(items.prefix(10))) { entry in
                            NavigationLink(value: entry.item) { Top10Card(item: entry.item, rank: entry.rank) }
                                .buttonStyle(.plain)
                                .contextMenu { TitleContextMenu(item: entry.item) }
                        }
                    case .feature:
                        rail(items, pages: true) { item in
                            NavigationLink(value: item) { FeatureCard(item: item, caption: Format.yearAndRating(item)) }
                                .buttonStyle(.plain)
                                .contextMenu { TitleContextMenu(item: item) }
                        }
                    }
                }
            case .because:
                if !items.isEmpty { titles(items) }
            case .recentlyWatched:
                if !items.isEmpty {
                    rail(items) { item in
                        NavigationLink(value: item) { WideCard(item: item, caption: current.captions[item.id]) }
                            .buttonStyle(.plain)
                            .contextMenu { TitleContextMenu(item: item) }
                    }
                }
            case .collection(let id):
                if let collection = model.preferences.collections.first(where: { $0.id == id }), !collection.folders.isEmpty {
                    rail(collection.folders) { folder in
                        NavigationLink {
                            CollectionFolderView(folder: folder)
                        } label: {
                            FolderCard(folder: folder)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .task(id: loadKey) {
            if state.loadedKey == nil, let cached = model.homeRowCache[row.id] { state = cached }
            guard state.loadedKey != loadKey else { return }
            // Loaded in an unstructured task: when launch rebuilds Home and cancels this view's
            // task, the fetch still finishes and lands in the cache instead of leaving the row empty.
            let start = state, key = loadKey
            var loaded = await Task { await load(from: start, key: key) }.value
            if loaded.loadedKey == nil, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled {
                    let retryFrom = loaded
                    loaded = await Task { await load(from: retryFrom, key: key) }.value
                }
            }
            model.homeRowCache[row.id] = loaded
            state = loaded
        }
    }

    private func rail<Item: Identifiable, Card: View>(_ items: [Item], pages: Bool = false,
                                                      @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        var reachEnd: (() -> Void)? = nil
        if pages { reachEnd = { Task { await loadMore() } } }
        // Spacing lives on the rail, so rows with nothing to show leave no gap on Home.
        // "Because You Watched" rows name the title they start from, which changes on refresh.
        return PosterRail(title: current.title ?? row.title, items: items, seeAll: current.seeAll ?? row.seeAll,
                          tag: current.title == nil ? row.tag : nil, onReachEnd: reachEnd, card: card)
            .padding(.bottom, 30)
    }

    private func titles(_ list: [MediaItem], pages: Bool = false) -> some View {
        let landscape = model.preferences.landscapeCards
        let showsTitle = !model.preferences.hideCardTitles
        return rail(list, pages: pages) { item in
            NavigationLink(value: item) {
                if landscape {
                    WideCard(item: item, caption: Format.yearAndRating(item), showsTitle: showsTitle)
                } else {
                    PosterCard(item: item, caption: Format.yearAndRating(item), showsTitle: showsTitle)
                }
            }
            .buttonStyle(.plain)
            .contextMenu { TitleContextMenu(item: item) }
        }
    }

    static func caption(for entry: WatchProgress) -> String {
        if let season = entry.season, let episode = entry.episode {
            return Episode.formatLine(season: season, episode: episode, title: entry.episodeTitle)
        }
        return Format.remaining(position: entry.position, duration: entry.duration)
    }

    // MARK: Loading

    private var loadKey: String { "\(refresh)-\(model.accountsRevision)" }

    /// A failed fetch keeps what the row already shows; it never empties it.
    private func load(from start: HomeRowState, key: String) async -> HomeRowState {
        var state = start
        var failed = false
        switch row.kind {
        case .continueWatching(.none) where model.trakt.isSignedIn:
            // The single row also shows what was paused on other Trakt apps, and Trakt's Up Next.
            state.paused = (try? await model.traktContinueWatching()) ?? []
        case .continueWatching, .watchlist, .favorites, .collection:
            break
        case .traktPaused:
            do { state.paused = try await model.traktContinueWatching() }
            catch { failed = true; Log.error("Trakt Continue Watching: \(Log.describe(error))", "home") }
        case .top10:
            do { state.items = Array(try await model.tmdb.trendingToday().prefix(10)) }
            catch { failed = true; Log.error("Top 10: \(Log.describe(error))", "home") }
        case .traktCalendar:
            do { state.upcoming = try await model.traktCalendar() }
            catch { failed = true; Log.error("Trakt calendar: \(Log.describe(error))", "home") }
        case .allWatchlists:
            state.items = await model.trackerWatchlists()
        case .traktWatchlist:
            do { state.items = try await model.traktWatchlistItems() }
            catch { failed = true; Log.error("Trakt watchlist: \(Log.describe(error))", "home") }
        case .because(let slot):
            if let found = await model.becauseYouWatched(slot: slot, refresh: refresh) {
                state.items = found.items
                state.title = "Because You Watched \(found.seed.title)"
                state.seeAll = .traktRelated(found.seed)
            } else {
                state.items = []
            }
        case .recentlyWatched:
            let entries = await model.recentlyWatchedEntries(limit: 20)
            state.items = entries.map(\.item)
            state.captions = Dictionary(entries.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
        case .addon, .tmdb, .tracker:
            do {
                let result = try await fetch(page: 1, skip: 0)
                state.items = result.page.items
                state.served = result.served
                state.hasMore = result.page.hasMore
                state.page = 1
            } catch {
                failed = true
                Log.error("\(row.title) (\(row.tag ?? "")): \(Log.describe(error))", "home")
            }
        }
        // A failed row tries again the next time it appears.
        state.loadedKey = failed ? nil : key
        return state
    }

    private func loadMore() async {
        guard state.hasMore, !isLoading, state.page > 0 else { return }
        isLoading = true
        defer { isLoading = false }
        guard let result = try? await fetch(page: state.page + 1, skip: state.served) else { state.hasMore = false; return }
        var seen = Set(state.items.map(\.id))
        let fresh = result.page.items.filter { seen.insert($0.id).inserted }
        state.items += fresh
        state.served += result.served
        state.page += 1
        state.hasMore = result.page.hasMore && !fresh.isEmpty
        model.homeRowCache[row.id] = state
    }

    private func fetch(page: Int, skip: Int) async throws -> (page: BrowsePage, served: Int) {
        switch row.kind {
        case .addon(let addonID, let type, let catalogID):
            guard let found = model.catalog(addonID: addonID, type: type, catalogID: catalogID) else {
                return (BrowsePage(items: [], hasMore: false), 0)
            }
            let (addon, catalog) = found
            let metas = try await model.addonClient.catalog(from: addon, catalog: catalog, genre: catalog.requiredGenre, skip: skip)
            return (BrowsePage(items: metas.map(\.mediaItem), hasMore: catalog.supportsSkip && !metas.isEmpty), metas.count)
        case .tmdb(let list):
            let result = try await model.tmdb.listPage(list, page: page)
            return (result, result.items.count)
        case .tracker(let source):
            let result = try await model.trackerPage(source, served: skip, page: page)
            return (result, result.items.count)
        default:
            return (BrowsePage(items: [], hasMore: false), 0)
        }
    }
}

/// What a Home row has loaded, kept by the model across view recreation.
struct HomeRowState {
    var items: [MediaItem] = []
    var paused: [TraktPausedEntry] = []
    var upcoming: [CalendarItem] = []
    /// A title and See All that depend on what loaded ("Because You Watched …").
    var title: String?
    var seeAll: BrowseSource?
    var captions: [String: String] = [:]
    var page = 0
    var served = 0
    var hasMore = true
    var loadedKey: String?
}

/// One card in the single Continue Watching row, from this device or from Trakt.
struct MergedResume: Identifiable, Hashable {
    var item: MediaItem
    var progress: Double
    var caption: String
    var localID: String?
    var id: String { item.id }
}
