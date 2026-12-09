import Foundation
import NextupKit

/// Everything a browse grid can show: Discover's sources, every row's See All, and the pages a
/// title opens (a person, a genre, a studio or network, a franchise).
enum BrowseSource: Hashable, Codable {
    /// TMDB discover with free filters (Discover's TMDB source).
    case tmdbDiscover
    /// A fixed TMDB list (Trending, Popular, Top Rated…), by `TMDBClient.ListKind` raw value.
    case tmdbList(String)
    /// Today's Top 10.
    case top10
    /// A genre, as TMDB discover filtered to it.
    case genre(TMDBRef, MediaKind)
    /// A studio (`role` "company") or a TV network (`role` "network").
    case company(TMDBRef, MediaKind)
    case person(TMDBRef)
    case collection(TMDBRef)
    /// An addon catalog. `addonID` is `InstalledAddon.id`.
    case addonCatalog(addonID: String, type: String, catalogID: String)
    case continueWatching
    case watchlist
    /// This device's watchlist plus Trakt's, Simkl's Plan to Watch and MDBList's (One Watchlist Row).
    case allWatchlists
    case favorites
    case traktWatchlist
    case traktPaused
    /// Episodes of followed shows airing soon (Trakt calendar).
    case traktCalendar
    /// One list of an imported collection folder.
    case collectionSource(CollectionSource)
    /// A Simkl library bucket, by `SimklClient.Status` raw value.
    case simkl(String)
    case mdblistWatchlist
    case mdblist(id: Int, name: String)

    var isTMDBDiscover: Bool {
        switch self {
        case .tmdbDiscover, .genre, .company: return true
        default: return false
        }
    }

    var isAddonCatalog: Bool {
        if case .addonCatalog = self { return true }
        return false
    }

    /// The filters a TMDB discover source starts with.
    var initialDiscoverFilter: DiscoverFilter? {
        switch self {
        case .tmdbDiscover: return DiscoverFilter()
        case .genre(let genre, let kind): return DiscoverFilter(kind: kind, genreID: genre.id)
        case .company(let company, let kind):
            return company.role == "network"
                ? DiscoverFilter(kind: .series, networkID: company.id)
                : DiscoverFilter(kind: kind, companyID: company.id)
        default: return nil
        }
    }

    /// Sources the app already holds in full, so sorting and the Type filter work on the device.
    var sortsLocally: Bool { !isTMDBDiscover }

    /// Sources that mix movies and shows, so a Type filter makes sense.
    var mixesKinds: Bool {
        switch self {
        case .top10, .person, .continueWatching, .watchlist, .allWatchlists, .favorites, .traktWatchlist, .traktPaused,
             .simkl, .mdblistWatchlist, .mdblist: return true
        default: return false
        }
    }

    @MainActor
    func title(in model: AppModel) -> String {
        switch self {
        case .tmdbDiscover: return "TMDB"
        case .tmdbList(let raw): return TMDBClient.ListKind(rawValue: raw)?.title ?? "TMDB"
        case .top10: return "Top 10 Today"
        case .genre(let genre, _): return genre.name
        case .company(let company, _): return company.name
        case .person(let person): return person.name
        case .collection(let collection): return collection.name
        case .addonCatalog(let addonID, let type, let catalogID):
            guard let found = model.catalog(addonID: addonID, type: type, catalogID: catalogID) else { return "Catalog" }
            return found.1.name ?? found.1.id.capitalized
        case .continueWatching: return "Continue Watching"
        case .watchlist, .allWatchlists: return "Watchlist"
        case .favorites: return "Favorites"
        case .traktWatchlist: return "Trakt Watchlist"
        case .traktPaused: return "Paused on Trakt"
        case .traktCalendar: return "Airing Soon"
        case .collectionSource(let source): return model.label(for: source)
        case .simkl(let raw): return SimklClient.Status(rawValue: raw)?.title ?? "Simkl"
        case .mdblistWatchlist: return "Watchlist"
        case .mdblist(_, let name): return name
        }
    }

    /// The addon's name, shown beside a catalog's title the way the Flutter app labels its rows.
    @MainActor
    func tag(in model: AppModel) -> String? {
        switch self {
        case .simkl: return "Simkl"
        case .mdblist, .mdblistWatchlist: return "MDBList"
        default: break
        }
        if case .addonCatalog(let addonID, let type, let catalogID) = self {
            return model.catalog(addonID: addonID, type: type, catalogID: catalogID)?.0.manifest.name
        }
        return nil
    }

    /// For remembering Discover's last source.
    var encoded: String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }

    init?(encoded: String) {
        guard !encoded.isEmpty, let value = try? JSONDecoder().decode(BrowseSource.self, from: Data(encoded.utf8)) else { return nil }
        self = value
    }
}

extension AppModel {
    /// An enabled addon's catalog, by the ids a `BrowseSource` or Home row stores.
    func catalog(addonID: String, type: String, catalogID: String) -> (InstalledAddon, AddonManifest.Catalog)? {
        guard let addon = addons.first(where: { $0.id == addonID }),
              let catalog = addon.manifest.catalogs.first(where: { $0.type == type && $0.id == catalogID }) else { return nil }
        return (addon, catalog)
    }

    /// Every enabled addon catalog that can be browsed without typing, movies and shows only,
    /// in the order the addons are listed in Settings.
    var browsableCatalogs: [(addon: InstalledAddon, catalog: AddonManifest.Catalog)] {
        addons.filter(\.enabled).flatMap { addon in
            addon.manifest.catalogs
                .filter { $0.isBrowsable && ["movie", "series"].contains($0.type) }
                .map { (addon: addon, catalog: $0) }
        }
    }
}
