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
