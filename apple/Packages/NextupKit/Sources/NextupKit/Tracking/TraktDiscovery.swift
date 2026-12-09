import Foundation

/// Trakt's public charts. Each exists for movies and for shows (Box Office is movies only).
public enum TraktChart: String, Codable, CaseIterable, Hashable, Sendable {
    case trending, popular, anticipated, boxoffice, watched, played, collected, favorited

    public var title: String {
        switch self {
        case .trending: return "Trending"
        case .popular: return "Popular"
        case .anticipated: return "Most Anticipated"
        case .boxoffice: return "Box Office"
        case .watched: return "Most Watched This Week"
        case .played: return "Most Played This Week"
        case .collected: return "Most Collected This Week"
        case .favorited: return "Most Favorited This Week"
        }
    }

    public func supports(_ kind: MediaKind) -> Bool { self != .boxoffice || kind == .movie }

    /// Box Office is a fixed top 10; the rest page.
    var pages: Bool { self != .boxoffice }

    func path(_ kind: MediaKind) -> String {
        let type = kind == .movie ? "movies" : "shows"
        switch self {
        case .watched, .played, .collected, .favorited: return "/\(type)/\(rawValue)/weekly"
        default: return "/\(type)/\(rawValue)"
        }
    }
}

/// The signed-in user's own Trakt collections, movies and shows together.
public enum TraktLibrary: String, Codable, CaseIterable, Hashable, Sendable {
    case recommendations, history, collection, ratings, favorites

    public var title: String {
        switch self {
        case .recommendations: return "Recommended for You"
        case .history: return "Recently Watched"
        case .collection: return "Collection"
        case .ratings: return "Rated"
        case .favorites: return "Favorites"
        }
    }
}

/// A Trakt list: one of yours, one you liked, or a popular or trending public list.
public struct TraktList: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    /// The owner's slug, which the items endpoint needs.
    public var user: String
    public var itemCount: Int?
    public var likes: Int?

    public init(id: Int, name: String, user: String, itemCount: Int? = nil, likes: Int? = nil) {
        self.id = id
        self.name = name
        self.user = user
        self.itemCount = itemCount
        self.likes = likes
    }

    /// Same list whatever its counts say now, so a remembered list is still found.
    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Where to look for public lists.
public enum TraktListDirectory: String, Sendable { case mine, liked, popular, trending }

/// Trakt's progress for one show: what to watch next.
public struct TraktShowProgress: Sendable, Hashable {
    public struct Next: Sendable, Hashable { public var season: Int; public var number: Int; public var title: String? }
    public var aired: Int
    public var completed: Int
    public var lastWatchedAt: Date?
    public var next: Next?
}

/// Decodes each array element on its own, so one odd entry never empties a whole page.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// A movie or show as Trakt sends it; every field optional because Trakt leaves some out.
struct TraktLooseTitle: Decodable, Hashable {
    var title: String?
    var year: Int?
    var ids: TraktClient.IDs?
    var overview: String?
    var rating: Double?

    func item(_ kind: MediaKind) -> MediaItem? {
        guard let ids, ids.imdb != nil || ids.tmdb != nil, let title, !title.isEmpty else { return nil }
        return MediaItem(kind: kind, tmdbID: ids.tmdb, imdbID: ids.imdb, title: title, year: year,
                         overview: overview ?? "", rating: rating)
    }
}

/// One element of any Trakt list response: wrapped (`{"movie": {...}}`, `{"show": {...}}`,
/// `{"episode": .., "show": ..}`) or bare (popular and recommendations send the title itself).
struct TraktListEntry: Decodable {
    var type: String?
    var movie: TraktLooseTitle?
    var show: TraktLooseTitle?
    var title: String?
    var year: Int?
    var ids: TraktClient.IDs?

    /// The title this entry is about. Seasons and episodes stand for their show; people are skipped.
    func item(bare kind: MediaKind?) -> MediaItem? {
        if let movie { return movie.item(.movie) }
        if let show { return show.item(.series) }
        guard let kind, type == nil || type == "movie" || type == "show" else { return nil }
        return TraktLooseTitle(title: title, year: year, ids: ids).item(kind)
    }
}

extension TraktClient {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            return ISO8601DateFormatter.flexible.date(from: s) ?? Date.distantPast
        }
        return decoder
    }()

    /// Signed in: the user's token (Trakt personalises nothing on public charts, but it lifts
    /// rate limits). Signed out: the app key only, which the public endpoints accept.
    func requestHeaders(auth: Bool) async throws -> [String: String] {
        if isSignedIn { return try await headers() }
        if auth { throw HTTPError.notConfigured("Trakt") }
        return ["trakt-api-version": "2", "trakt-api-key": Self.clientID]
    }

    /// GET with Trakt's pagination headers read. `pageCount` is nil when the endpoint doesn't page.
    func get<T: Decodable>(_ type: T.Type, _ path: String, query: [String: String?] = [:], auth: Bool,
                           cacheFor maxAge: TimeInterval? = nil) async throws -> (value: T, pageCount: Int?) {
        let url = try URL.build(base + path, query: query)
        let headers = try await requestHeaders(auth: auth)
        if let maxAge {
            // Cached answers carry no headers: page on as long as a page came back full.
            let value = try await http.json(T.self, "GET", url, headers: headers, decoder: Self.decoder, cacheFor: maxAge)
            return (value, nil)
        }
        let (data, response) = try await http.data("GET", url, headers: headers)
        guard (200..<300).contains(response.statusCode) else {
            throw HTTPError.status(response.statusCode, String(decoding: data, as: UTF8.self))
        }
        do {
            let value = try Self.decoder.decode(T.self, from: data)
            let count = (response.value(forHTTPHeaderField: "X-Pagination-Page-Count")).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return (value, count)
        } catch {
            if let decoding = error as? DecodingError {
                Log.error("Decoding Trakt \(path): \(HTTPClient.summary(decoding))", "trakt")
            }
            throw HTTPError.decoding(path)
        }
    }

    /// One page of any list of titles. Repeats (several episodes of one show) are folded.
    func titlesPage(_ path: String, bare kind: MediaKind?, query: [String: String?] = [:], page: Int, limit: Int,
                    auth: Bool, cacheFor maxAge: TimeInterval? = nil) async throws -> BrowsePage {
        var query = query
        query["page"] = String(page)
        query["limit"] = String(limit)
        let (entries, pageCount) = try await get([Lenient<TraktListEntry>].self, path, query: query, auth: auth, cacheFor: maxAge)
        var seen = Set<String>()
        let items = entries.compactMap { $0.value?.item(bare: kind) }.filter { seen.insert($0.id).inserted }
        let hasMore = pageCount.map { page < $0 } ?? (entries.count >= limit)
        return BrowsePage(items: items, hasMore: hasMore)
    }

    // MARK: Discovery

    public func chart(_ chart: TraktChart, kind: MediaKind, page: Int, limit: Int = 30) async throws -> BrowsePage {
        guard chart.supports(kind) else { return BrowsePage(items: [], hasMore: false) }
        var result = try await titlesPage(chart.path(kind), bare: kind, page: page, limit: limit, auth: false, cacheFor: 3600)
        if !chart.pages { result.hasMore = false }
        return result
    }

    /// Titles Trakt relates to this one ("Because you watched").
    public func related(to item: MediaItem, limit: Int = 20) async throws -> [MediaItem] {
        // Trakt looks titles up by IMDb id or its own slug/id; a bare TMDB number would be read as a Trakt id.
        guard let id = item.imdbID else { return [] }
        let type = item.kind == .movie ? "movies" : "shows"
        return try await titlesPage("/\(type)/\(id)/related", bare: item.kind, page: 1, limit: limit,
                                    auth: false, cacheFor: 6 * 3600).items
    }

    /// One page of the user's own collection. Recommendations, collection and favorites mix
    /// movies and shows on page 1 and don't page further.
    public func library(_ library: TraktLibrary, page: Int, limit: Int = 50) async throws -> BrowsePage {
        switch library {
        case .history:
            return try await titlesPage("/sync/history", bare: nil, page: page, limit: limit, auth: true)
        case .ratings:
            return try await titlesPage("/sync/ratings", bare: nil, page: page, limit: limit, auth: true)
        case .recommendations, .collection, .favorites:
            guard page == 1 else { return BrowsePage(items: [], hasMore: false) }
            func path(_ kind: MediaKind) -> String {
                let type = kind == .movie ? "movies" : "shows"
                switch library {
                case .recommendations: return "/recommendations/\(type)"
                case .collection: return "/sync/collection/\(type)"
                default: return "/users/me/favorites/\(type)"
                }
            }
            let query: [String: String?] = library == .recommendations
                ? ["ignore_collected": "true", "ignore_watchlisted": "true"] : [:]
            async let movies = titlesPage(path(.movie), bare: .movie, query: query, page: 1, limit: limit, auth: true)
            async let shows = titlesPage(path(.series), bare: .series, query: query, page: 1, limit: limit, auth: true)
            let (m, s) = try await (movies.items, shows.items)
            // Recommendations alternate so neither kind buries the other; the rest keep Trakt's order.
            var mixed: [MediaItem] = []
            if library == .recommendations {
                for index in 0..<max(m.count, s.count) {
                    if index < m.count { mixed.append(m[index]) }
                    if index < s.count { mixed.append(s[index]) }
                }
            } else {
                mixed = m + s
            }
            return BrowsePage(items: mixed, hasMore: false)
        }
    }

    // MARK: Lists

    private struct RawList: Decodable {
        struct User: Decodable { var username: String?; var ids: Slug? }
        struct Slug: Decodable { var slug: String? }
        struct IDs: Decodable { var trakt: Int?; var slug: String? }
        var name: String?
        var ids: IDs?
        var item_count: Int?
        var likes: Int?
        var user: User?
        var privacy: String?

        var list: TraktList? {
            guard let id = ids?.trakt, let name, let owner = user?.ids?.slug ?? user?.username else { return nil }
            return TraktList(id: id, name: name, user: owner, itemCount: item_count, likes: likes)
        }
    }

    private struct WrappedList: Decodable { var list: RawList? }

    public func lists(_ directory: TraktListDirectory, limit: Int = 30) async throws -> [TraktList] {
        switch directory {
        case .mine:
            let (raw, _) = try await get([Lenient<RawList>].self, "/users/me/lists", auth: true)
            return raw.compactMap { $0.value?.list }
        case .liked:
            let (raw, _) = try await get([Lenient<WrappedList>].self, "/users/me/likes/lists", query: ["limit": String(limit)], auth: true)
            return raw.compactMap { $0.value?.list?.list }
        case .popular, .trending:
            let (raw, _) = try await get([Lenient<WrappedList>].self, "/lists/\(directory.rawValue)", query: ["limit": String(limit)],
                                         auth: false, cacheFor: 6 * 3600)
            return raw.compactMap { $0.value?.list?.list }
        }
    }

    public func listItems(_ list: TraktList, page: Int, limit: Int = 50) async throws -> BrowsePage {
        try await titlesPage("/users/\(list.user)/lists/\(list.id)/items", bare: nil, page: page, limit: limit, auth: false)
    }

    // MARK: Watched history

    private struct Activities: Decodable {
        struct Watched: Decodable { var watched_at: String? }
        struct Hidden: Decodable { var hidden_at: String? }
        var movies: Watched?
        var episodes: Watched?
        var shows: Hidden?
    }

    /// Changes whenever something is watched, unwatched or hidden on any Trakt app, so the full
    /// history is only downloaded again when it moved.
    public func watchedActivity() async throws -> String {
        let (value, _) = try await get(Activities.self, "/sync/last_activities", auth: true)
        return [value.movies?.watched_at, value.episodes?.watched_at, value.shows?.hidden_at].map { $0 ?? "-" }.joined(separator: "|")
    }

    private struct WatchedMovieRow: Decodable {
        var last_watched_at: Date?
        var movie: TraktLooseTitle
    }

    private struct WatchedShowRow: Decodable {
        struct Season: Decodable {
            struct Ep: Decodable { var number: Int; var last_watched_at: Date? }
            var number: Int
            var episodes: [Lenient<Ep>]?
        }
        var last_watched_at: Date?
        var reset_at: Date?
        var show: TraktLooseTitle
        var seasons: [Season]?
    }

    /// Every page of an endpoint that may or may not page (Trakt added paging to these later).
    private func allPages<T: Decodable>(_ type: T.Type, _ path: String) async throws -> [T] {
        var result: [T] = []
        var page = 1
        while page <= 200 {
            let (rows, count) = try await get([T].self, path, query: ["page": String(page), "limit": "250"], auth: true)
            result += rows
            guard let count, page < count, !rows.isEmpty else { break }
            page += 1
        }
        return result
    }

    /// Everything the user has watched on Trakt: movies, and per show the episodes since its last
    /// progress reset (a rewatch started with "Reset progress" counts from zero, as on Trakt).
    public func watchedHistory() async throws -> WatchedHistory.Snapshot {
        async let movieRows = allPages(Lenient<WatchedMovieRow>.self, "/sync/watched/movies")
        async let showRows = allPages(Lenient<WatchedShowRow>.self, "/sync/watched/shows")
        var snapshot = WatchedHistory.Snapshot()
        for row in try await movieRows.compactMap(\.value) {
            guard let item = row.movie.item(.movie) else { continue }
            snapshot.movies.append(.init(item: item, lastWatchedAt: row.last_watched_at))
        }
        for row in try await showRows.compactMap(\.value) {
            guard let item = row.show.item(.series) else { continue }
            var episodes: [String] = []
            for season in row.seasons ?? [] {
                for episode in (season.episodes ?? []).compactMap(\.value) {
                    if let reset = row.reset_at, let watched = episode.last_watched_at, watched < reset { continue }
                    episodes.append(WatchedHistory.episodeKey(season: season.number, episode: episode.number))
                }
            }
            snapshot.shows.append(.init(item: item, traktID: row.show.ids?.trakt, episodes: episodes, lastWatchedAt: row.last_watched_at))
        }
        return snapshot
    }

    /// Shows the user hid from Trakt's progress ("Stop watching").
    public func hiddenProgressShows() async throws -> [MediaItem] {
        struct Row: Decodable { var show: TraktLooseTitle? }
        let rows = try await allPages(Lenient<Row>.self, "/users/hidden/progress_watched")
        return rows.compactMap { $0.value?.show?.item(.series) }
    }

    /// Trakt's own idea of where a show stands: aired vs watched episodes and the next one.
    public func progress(showID: String) async throws -> TraktShowProgress {
        struct Raw: Decodable {
            struct Next: Decodable { var season: Int; var number: Int; var title: String? }
            var aired: Int?
            var completed: Int?
            var last_watched_at: Date?
            var next_episode: Next?
        }
        let (raw, _) = try await get(Raw.self, "/shows/\(showID)/progress/watched", query: ["specials": "false", "count_specials": "false"], auth: true)
        return TraktShowProgress(aired: raw.aired ?? 0, completed: raw.completed ?? 0, lastWatchedAt: raw.last_watched_at,
                                 next: raw.next_episode.map { .init(season: $0.season, number: $0.number, title: $0.title) })
    }

    /// Adds to or removes from the watched history: a movie, a whole show, a season, or episodes.
    public func setWatched(_ watched: Bool, item: MediaItem, season: Int? = nil, episodes: [Int]? = nil) async throws {
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = tmdb }
        guard !ids.isEmpty else { return }
        var entry: [String: Any] = ["ids": ids]
        if watched { entry["watched_at"] = ISO8601DateFormatter().string(from: Date()) }
        let payload: [String: Any]
        if item.kind == .movie {
            payload = ["movies": [entry]]
        } else {
            if let season {
                var seasonEntry: [String: Any] = ["number": season]
                if let episodes { seasonEntry["episodes"] = episodes.map { ["number": $0] } }
                entry["seasons"] = [seasonEntry]
            }
            payload = ["shows": [entry]]
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let path = watched ? "/sync/history" : "/sync/history/remove"
        try await http.send("POST", try URL.build(base + path), headers: try await headers(), body: .json(body))
    }
}
