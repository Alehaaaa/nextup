import SwiftUI
import NextupKit

/// What a Home row shows. Ids follow the Flutter app's (`cw:movies`, `watchlist:series`,
/// `addonId:type:catalogId`…) so arrangements read the same way in both apps.
enum HomeRowKind: Hashable {
    /// nil = movies and shows together.
    case continueWatching(MediaKind?)
    case top10
    case watchlist(MediaKind)
    case favorites
    case traktPaused
    case traktWatchlist
    /// Every watchlist in one row (Edit Home → One Watchlist Row).
    case allWatchlists
    case traktCalendar
    case addon(addonID: String, type: String, catalogID: String)
    case tmdb(TMDBClient.ListKind)
    /// An imported collection: its folders as tiles.
    case collection(String)
    /// A Simkl or MDBList list.
    case tracker(BrowseSource)
}

struct HomeRowSpec: Identifiable, Hashable {
    var id: String
    var title: String
    /// Secondary text after the title: the addon's name, or Movies / Shows.
    var tag: String?
    var kind: HomeRowKind
    var defaultOn: Bool
    /// The heading this row is listed under in Edit Home.
    var group: String

    var seeAll: BrowseSource? {
        switch kind {
        case .continueWatching: return .continueWatching
        case .top10: return nil
        case .watchlist: return .watchlist
        case .favorites: return .favorites
        case .traktPaused: return .traktPaused
        case .traktWatchlist: return .traktWatchlist
        case .allWatchlists: return .allWatchlists
        case .traktCalendar: return .traktCalendar
        case .addon(let addonID, let type, let catalogID): return .addonCatalog(addonID: addonID, type: type, catalogID: catalogID)
        case .tmdb(let list): return .tmdbList(list.rawValue)
        case .collection: return nil
        case .tracker(let source): return source
        }
    }
}

extension AppModel {
    /// Every row Home can show, in the Flutter app's default order: Continue Watching, Top 10,
    /// watchlist and favourites, tracker rows, then addon catalogs. TMDB's lists come last and
    /// are on by default only when no addon catalogs are installed.
    var availableHomeRows: [HomeRowSpec] {
        var rows: [HomeRowSpec] = []
        let collectionRows = preferences.collections.map {
            HomeRowSpec(id: "collection:\($0.id)", title: $0.title, kind: .collection($0.id), defaultOn: true, group: "Collections")
        }
        let pinned = Set(preferences.collections.filter(\.pinToTop).map { "collection:\($0.id)" })
        rows += collectionRows.filter { pinned.contains($0.id) }
        if preferences.mergeContinueWatching {
            rows.append(HomeRowSpec(id: "cw", title: "Continue Watching", kind: .continueWatching(nil), defaultOn: true, group: "Continue Watching"))
        } else {
            rows.append(HomeRowSpec(id: "cw:movies", title: "Continue Watching", tag: "Movies", kind: .continueWatching(.movie),
                                    defaultOn: true, group: "Continue Watching"))
            rows.append(HomeRowSpec(id: "cw:series", title: "Continue Watching", tag: "Shows", kind: .continueWatching(.series),
                                    defaultOn: true, group: "Continue Watching"))
        }
        // One row means one row: Trakt's paused items join it instead of getting their own.
        if trakt.isSignedIn && !preferences.mergeContinueWatching {
            rows.append(HomeRowSpec(id: "trakt:paused", title: "Continue Watching", tag: "Trakt", kind: .traktPaused,
                                    defaultOn: true, group: "Continue Watching"))
        }
        if hasTMDB {
            rows.append(HomeRowSpec(id: "top10", title: "Top 10 Today", kind: .top10, defaultOn: true, group: "Charts"))
        }
        let merged = preferences.mergeWatchlists
        if merged {
            rows.append(HomeRowSpec(id: "watchlist:all", title: "Watchlist", kind: .allWatchlists, defaultOn: true, group: "My Lists"))
        } else {
            rows.append(HomeRowSpec(id: "watchlist:movies", title: "My Watchlist", tag: "Movies", kind: .watchlist(.movie),
                                    defaultOn: true, group: "My Lists"))
            rows.append(HomeRowSpec(id: "watchlist:series", title: "My Watchlist", tag: "Shows", kind: .watchlist(.series),
                                    defaultOn: true, group: "My Lists"))
        }
        rows.append(HomeRowSpec(id: "fav:titles", title: "Favorites", kind: .favorites, defaultOn: true, group: "My Lists"))
        if trakt.isSignedIn {
            rows.append(HomeRowSpec(id: "upcoming:airing", title: "Airing Soon", tag: "Trakt", kind: .traktCalendar,
                                    defaultOn: true, group: "Upcoming"))
        }
        if trakt.isSignedIn && !merged {
            rows.append(HomeRowSpec(id: "trakt:watchlist", title: "Watchlist", tag: "Trakt", kind: .traktWatchlist,
                                    defaultOn: false, group: "Trakt"))
        }
        rows += collectionRows.filter { !pinned.contains($0.id) }
        if simkl.isSignedIn {
            for status in SimklClient.Status.allCases where !(merged && status == .plantowatch) {
                rows.append(HomeRowSpec(id: "simkl:\(status.rawValue)", title: status.title, tag: "Simkl", kind: .tracker(.simkl(status.rawValue)),
                                        defaultOn: status == .watching || status == .plantowatch, group: "Simkl"))
            }
        }
        if mdblist.isConfigured {
            if !merged {
                rows.append(HomeRowSpec(id: "mdblist:watchlist", title: "Watchlist", tag: "MDBList", kind: .tracker(.mdblistWatchlist),
                                        defaultOn: true, group: "MDBList"))
            }
            for list in mdblistLists {
                rows.append(HomeRowSpec(id: "mdblist:\(list.id)", title: list.name, tag: "MDBList", kind: .tracker(.mdblist(id: list.id, name: list.name)),
                                        defaultOn: false, group: "MDBList"))
            }
        }
        let catalogs = browsableCatalogs
        for entry in catalogs {
            let catalog = entry.catalog
            rows.append(HomeRowSpec(id: "\(entry.addon.id):\(catalog.type):\(catalog.id)",
                                    title: catalog.name ?? catalog.id.capitalized,
                                    tag: entry.addon.manifest.name,
                                    kind: .addon(addonID: entry.addon.id, type: catalog.type, catalogID: catalog.id),
                                    defaultOn: true, group: entry.addon.manifest.name))
        }
        if hasTMDB {
            for list in TMDBClient.ListKind.allCases {
                rows.append(HomeRowSpec(id: "tmdb:\(list.rawValue)", title: list.title, tag: "TMDB", kind: .tmdb(list),
                                        defaultOn: catalogs.isEmpty, group: "TMDB"))
            }
        }
        return rows
    }

    /// All available rows in the user's order.
    var arrangedHomeRows: [HomeRowSpec] {
        let rows = availableHomeRows
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return HomeArrangement.arrange(rows.map(\.id), order: preferences.homeRowOrder).compactMap { byID[$0] }
    }

    /// What Home draws, top to bottom.
    var homeRows: [HomeRowSpec] { arrangedHomeRows.filter(isHomeRowOn) }

    func isHomeRowOn(_ row: HomeRowSpec) -> Bool {
        preferences.homeRowVisibility[row.id] ?? row.defaultOn
    }

    func setHomeRow(_ row: HomeRowSpec, on: Bool) {
        preferences.homeRowVisibility[row.id] = on == row.defaultOn ? nil : on
    }

    func moveHomeRows(_ visible: [HomeRowSpec], from source: IndexSet, to destination: Int) {
        var ids = visible.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        preferences.homeRowOrder = HomeArrangement.save(ids, previous: preferences.homeRowOrder)
    }
}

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

    /// This device's progress first, then Trakt's paused items it doesn't already have.
    private var mergedContinueWatching: [MergedResume] {
        let local = model.continueWatching().map {
            MergedResume(item: $0.item, progress: $0.fraction, caption: Self.caption(for: $0), localID: $0.id)
        }
        let known = Set(local.map(\.item.id))
        let remote = paused.filter { !known.contains($0.item.id) }.map {
            MergedResume(item: $0.item, progress: $0.progress, caption: $0.caption, localID: nil)
        }
        return local + remote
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
                    rail(Array(items.prefix(10).enumerated().map { RankedItem(rank: $0.offset + 1, item: $0.element) })) { entry in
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
                let merged = AppModel.uniqued(model.watchlist + items)
                if !merged.isEmpty { titles(merged) }
            case .traktWatchlist, .addon, .tmdb, .tracker:
                if !items.isEmpty { titles(items, pages: true) }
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
        return PosterRail(title: row.title, items: items, seeAll: row.seeAll, tag: row.tag, onReachEnd: reachEnd, card: card)
            .padding(.bottom, 30)
    }

    private func titles(_ list: [MediaItem], pages: Bool = false) -> some View {
        let landscape = model.preferences.landscapeCards
        let showsTitle = !model.preferences.hideCardTitles
        return rail(list, pages: pages) { item in
            NavigationLink(value: item) {
                if landscape {
                    WideCard(item: item, caption: Self.facts(item), showsTitle: showsTitle)
                } else {
                    PosterCard(item: item, caption: Self.facts(item), showsTitle: showsTitle)
                }
            }
            .buttonStyle(.plain)
            .contextMenu { TitleContextMenu(item: item) }
        }
    }

    static func facts(_ item: MediaItem) -> String {
        [item.year.map(String.init), item.rating.map { String(format: "★ %.1f", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func caption(for entry: WatchProgress) -> String {
        if let season = entry.season, let episode = entry.episode {
            return String(format: "S%02dE%02d", season, episode) + (entry.episodeTitle.map { " · \($0)" } ?? "")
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
            // The single row also shows what was paused on other Trakt apps.
            state.paused = (try? await model.traktPaused()) ?? []
        case .continueWatching, .watchlist, .favorites, .collection:
            break
        case .traktPaused:
            do { state.paused = try await model.traktPaused() }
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
            let result = try await model.trackerPage(source, served: skip)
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
    var page = 0
    var served = 0
    var hasMore = true
    var loadedKey: String?
}

private struct RankedItem: Identifiable {
    let rank: Int
    let item: MediaItem
    var id: String { item.id }
}

/// Edit Home: switch rows on or off and drag them into order, like the Flutter app's Home Rows
/// page (and Cedar's Edit Branch).
struct HomeEditorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let rows = model.arrangedHomeRows
        List {
            Section {
                ForEach(rows) { row in
                    Toggle(isOn: Binding(get: { model.isHomeRowOn(row) }, set: { model.setHomeRow(row, on: $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                            Text(row.tag.map { "\($0) · \(row.group)" } ?? row.group)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { model.moveHomeRows(rows, from: $0, to: $1) }
            } footer: {
                Text("Drag rows to change their order. New addon catalogs are added at the end.")
            }
            Section("Cards") {
                Toggle("Landscape Artwork", isOn: $model.preferences.landscapeCards)
                Toggle("Hide Titles and Ratings", isOn: $model.preferences.hideCardTitles)
                Toggle("One Continue Watching Row", isOn: $model.preferences.mergeContinueWatching)
                Toggle("One Watchlist Row", isOn: $model.preferences.mergeWatchlists)
                Toggle("Featured Carousel", isOn: $model.preferences.showHero)
            }
            Section {
                Button("Reset to Default Order", role: .destructive) {
                    model.preferences.homeRowOrder = []
                    model.preferences.homeRowVisibility = [:]
                }
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
        .navigationTitle("Edit Home")
        .inlineTitle()
    }
}

/// One card in the single Continue Watching row, from this device or from Trakt.
struct MergedResume: Identifiable, Hashable {
    var item: MediaItem
    var progress: Double
    var caption: String
    var localID: String?
    var id: String { item.id }
}
