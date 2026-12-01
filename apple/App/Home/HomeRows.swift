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
    case addon(addonID: String, type: String, catalogID: String)
    case tmdb(TMDBClient.ListKind)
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
        case .addon(let addonID, let type, let catalogID): return .addonCatalog(addonID: addonID, type: type, catalogID: catalogID)
        case .tmdb(let list): return .tmdbList(list.rawValue)
        }
    }
}

extension AppModel {
    /// Every row Home can show, in the Flutter app's default order: Continue Watching, Top 10,
    /// watchlist and favourites, tracker rows, then addon catalogs. TMDB's lists come last and
    /// are on by default only when no addon catalogs are installed.
    var availableHomeRows: [HomeRowSpec] {
        var rows: [HomeRowSpec] = []
        if preferences.mergeContinueWatching {
            rows.append(HomeRowSpec(id: "cw", title: "Continue Watching", kind: .continueWatching(nil), defaultOn: true, group: "Continue Watching"))
        } else {
            rows.append(HomeRowSpec(id: "cw:movies", title: "Continue Watching", tag: "Movies", kind: .continueWatching(.movie),
                                    defaultOn: true, group: "Continue Watching"))
            rows.append(HomeRowSpec(id: "cw:series", title: "Continue Watching", tag: "Shows", kind: .continueWatching(.series),
                                    defaultOn: true, group: "Continue Watching"))
        }
        if hasTMDB {
            rows.append(HomeRowSpec(id: "top10", title: "Top 10 Today", kind: .top10, defaultOn: true, group: "Charts"))
        }
        rows.append(HomeRowSpec(id: "watchlist:movies", title: "My Watchlist", tag: "Movies", kind: .watchlist(.movie),
                                defaultOn: true, group: "My Lists"))
        rows.append(HomeRowSpec(id: "watchlist:series", title: "My Watchlist", tag: "Shows", kind: .watchlist(.series),
                                defaultOn: true, group: "My Lists"))
        rows.append(HomeRowSpec(id: "fav:titles", title: "Favorites", kind: .favorites, defaultOn: true, group: "My Lists"))
        if trakt.isSignedIn {
            rows.append(HomeRowSpec(id: "trakt:paused", title: "Continue Watching", tag: "Trakt", kind: .traktPaused,
                                    defaultOn: true, group: "Trakt"))
            rows.append(HomeRowSpec(id: "trakt:watchlist", title: "Watchlist", tag: "Trakt", kind: .traktWatchlist,
                                    defaultOn: false, group: "Trakt"))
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

    @State private var items: [MediaItem] = []
    @State private var paused: [TraktPausedEntry] = []
    @State private var page = 0
    @State private var served = 0
    @State private var hasMore = true
    @State private var isLoading = false

    var body: some View {
        Group {
            switch row.kind {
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
            case .traktWatchlist, .addon, .tmdb:
                if !items.isEmpty { titles(items, pages: true) }
            }
        }
        .task(id: "\(refresh)-\(model.accountsRevision)") { await reload() }
    }

    private func rail<Item: Identifiable, Card: View>(_ items: [Item], pages: Bool = false,
                                                      @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        var reachEnd: (() -> Void)? = nil
        if pages { reachEnd = { Task { await loadMore() } } }
        return PosterRail(title: row.title, items: items, seeAll: row.seeAll, tag: row.tag, onReachEnd: reachEnd, card: card)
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

    private func reload() async {
        switch row.kind {
        case .continueWatching, .watchlist, .favorites:
            return
        case .traktPaused:
            paused = (try? await model.traktPaused()) ?? []
        case .top10:
            items = (try? await model.tmdb.trendingToday()) ?? []
        case .traktWatchlist:
            items = (try? await model.traktWatchlistItems()) ?? []
        case .addon, .tmdb:
            page = 0
            served = 0
            hasMore = true
            isLoading = false
            var fresh: [MediaItem] = []
            if let result = try? await fetch(page: 1, skip: 0) {
                fresh = result.page.items
                served = result.served
                hasMore = result.page.hasMore
                page = 1
            }
            items = fresh
        }
    }

    private func loadMore() async {
        guard hasMore, !isLoading, page > 0 else { return }
        isLoading = true
        defer { isLoading = false }
        guard let result = try? await fetch(page: page + 1, skip: served) else { hasMore = false; return }
        var seen = Set(items.map(\.id))
        let fresh = result.page.items.filter { seen.insert($0.id).inserted }
        items += fresh
        served += result.served
        page += 1
        hasMore = result.page.hasMore && !fresh.isEmpty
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
        default:
            return (BrowsePage(items: [], hasMore: false), 0)
        }
    }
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
    @Environment(\.dismiss) private var dismiss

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
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}
