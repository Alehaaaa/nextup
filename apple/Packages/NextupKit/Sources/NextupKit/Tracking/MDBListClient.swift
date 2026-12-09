import Foundation

/// MDBList (https://api.mdblist.com) with the user's API key: their lists, watchlist and scrobbling.
public final class MDBListClient: @unchecked Sendable {
    private let base = "https://api.mdblist.com"
    private let secrets: SecretStoring
    let http: HTTPClient

    public init(secrets: SecretStoring, http: HTTPClient = .shared) {
        self.secrets = secrets
        self.http = http
    }

    public var apiKey: String? {
        let value = secrets.string(for: SecretKey.mdblistKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
    public var isConfigured: Bool { apiKey != nil }

    func url(_ path: String, _ query: [String: String?] = [:]) throws -> URL {
        guard let apiKey else { throw HTTPError.notConfigured("MDBList") }
        var query = query
        query["apikey"] = apiKey
        return try URL.build("\(base)\(path)", query: query)
    }

    public struct UserList: Decodable, Hashable, Sendable, Identifiable {
        public let id: Int
        public let name: String
        public let slug: String?
        public let items: Int?
        public let mediatype: String?
    }

    public struct Account: Decodable, Sendable { public let username: String? }

    public func account() async throws -> Account {
        try await http.json(Account.self, "GET", try url("/user"))
    }

    /// The lists the user made or saved.
    public func lists() async throws -> [UserList] {
        try await http.json([UserList].self, "GET", try url("/lists/user"))
    }

    struct Entry: Decodable {
        let id: FlexibleString?
        let imdb_id: String?
        let tvdb_id: FlexibleString?
        let title: String?
        let release_year: Int?
        let mediatype: String?
    }
    struct Items: Decodable { let movies: [Entry]?; let shows: [Entry]? }

    /// One page of a list (100 at a time), movies and shows in list order.
    public func listItems(id: Int, offset: Int = 0) async throws -> BrowsePage {
        let items = try await http.json(Items.self, "GET", try url("/lists/\(id)/items", ["limit": "100", "offset": String(offset), "unified": "true"]))
        let merged = Self.items(items)
        return BrowsePage(items: merged, hasMore: merged.count >= 100)
    }

    public func watchlist() async throws -> [MediaItem] {
        Self.items(try await http.json(Items.self, "GET", try url("/watchlist/items", ["limit": "500"])))
    }

    static func items(_ items: Items) -> [MediaItem] {
        ((items.movies ?? []) + (items.shows ?? [])).compactMap { entry in
            guard let title = entry.title else { return nil }
            let imdb = entry.imdb_id.flatMap { $0.hasPrefix("tt") ? $0 : nil }
            let tmdb = entry.id.flatMap { Int($0.value) }
            guard imdb != nil || tmdb != nil else { return nil }
            let kind: MediaKind = ["show", "series", "tv"].contains(entry.mediatype ?? "") ? .series : .movie
            return MediaItem(kind: kind, tmdbID: tmdb, imdbID: imdb, title: title, year: entry.release_year)
        }
    }

    /// Adds a movie or show to the MDBList watchlist, or removes it.
    public func setWatchlist(_ item: MediaItem, on: Bool) async throws {
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = tmdb }
        guard !ids.isEmpty else { return }
        let body = try JSONSerialization.data(withJSONObject: [item.kind == .movie ? "movies" : "shows": [["ids": ids]]])
        try await http.send("POST", try url("/watchlist/items/\(on ? "add" : "remove")"), body: .json(body))
    }

    /// `action` is start, pause or stop; `progress` 0…100.
    public func scrobble(_ action: TraktClient.ScrobbleAction, item: MediaItem, episode: (season: Int, number: Int)?, progress: Double) async throws {
        let body = try JSONSerialization.data(withJSONObject: Self.scrobblePayload(item: item, episode: episode, progress: progress))
        try await http.send("POST", try url("/scrobble/\(action.rawValue)"), body: .json(body))
    }

    static func scrobblePayload(item: MediaItem, episode: (season: Int, number: Int)?, progress: Double) -> [String: Any] {
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = tmdb }
        var payload: [String: Any] = ["progress": (max(0, min(100, progress)) * 100).rounded() / 100]
        if let episode, item.kind == .series {
            payload["show"] = ["ids": ids, "season": episode.season, "episode": episode.number]
        } else {
            payload["movie"] = ["ids": ids]
        }
        return payload
    }
}
