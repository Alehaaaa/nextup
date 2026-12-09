import Foundation

/// Simkl (https://simkl.docs.apiary.io), signed in with the PIN flow and the same public client
/// as the Flutter app. No client secret is involved.
public final class SimklClient: @unchecked Sendable {
    public static let clientID = "0631fe322a3107170567c72013708af7df580174efced0ed1ba96fbd71e94e93"
    private let base = "https://api.simkl.com"
    private let secrets: SecretStoring
    private let http: HTTPClient

    public init(secrets: SecretStoring, http: HTTPClient = .shared) {
        self.secrets = secrets
        self.http = http
    }

    public var token: String? {
        let value = secrets.string(for: SecretKey.simklToken)
        return value?.isEmpty == false ? value : nil
    }
    public var isSignedIn: Bool { token != nil }
    public func signOut() { secrets.set(nil, for: SecretKey.simklToken) }

    private var required: [String: String?] { ["client_id": Self.clientID, "app-name": "nextup", "app-version": "1.0"] }

    private func headers() throws -> [String: String] {
        guard let token else { throw HTTPError.notConfigured("Simkl") }
        return ["Authorization": "Bearer \(token)", "simkl-api-key": Self.clientID]
    }

    // MARK: PIN sign-in

    public struct PIN: Decodable, Hashable, Sendable {
        public let user_code: String
        public let verification_url: String?
        public let expires_in: Int?
        public let interval: Int?
    }

    public func requestPIN() async throws -> PIN {
        try await http.json(PIN.self, "GET", try URL.build("\(base)/oauth/pin", query: ["client_id": Self.clientID]))
    }

    /// True once the user approved the code; the token is then stored.
    public func poll(code: String) async throws -> Bool {
        struct Response: Decodable { let result: String?; let access_token: String? }
        let response = try await http.json(Response.self, "GET",
                                           try URL.build("\(base)/oauth/pin/\(code)", query: ["client_id": Self.clientID]))
        guard response.result == "OK", let token = response.access_token, !token.isEmpty else { return false }
        secrets.set(token, for: SecretKey.simklToken)
        return true
    }

    // MARK: Library

    public enum Status: String, CaseIterable, Sendable {
        case watching, plantowatch, completed, hold, dropped
        public var title: String {
            switch self {
            case .watching: return "Watching"
            case .plantowatch: return "Plan to Watch"
            case .completed: return "Completed"
            case .hold: return "On Hold"
            case .dropped: return "Dropped"
            }
        }
    }

    struct IDs: Decodable { let imdb: String?; let tmdb: FlexibleString?; let simkl: Int? }
    struct Content: Decodable { let title: String?; let year: Int?; let ids: IDs? }
    struct LibraryItem: Decodable { let show: Content?; let movie: Content?; let anime_type: String? }
    struct Library: Decodable { let shows: [LibraryItem]?; let movies: [LibraryItem]?; let anime: [LibraryItem]? }

    /// Movies, shows and anime in one bucket of the user's library, most recently changed first.
    public func library(_ status: Status) async throws -> [MediaItem] {
        let (data, response) = try await http.data("GET", try URL.build("\(base)/sync/all-items/all/\(status.rawValue)", query: required),
                                                   headers: try headers())
        guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode, "") }
        guard !data.isEmpty, data != Data("null".utf8),
              let library = try? JSONDecoder().decode(Library.self, from: data) else { return [] }
        let all = (library.movies ?? []) + (library.shows ?? []) + (library.anime ?? [])
        return all.compactMap(Self.item)
    }

    static func item(_ entry: LibraryItem) -> MediaItem? {
        let isMovie = entry.movie != nil || entry.anime_type == "movie"
        guard let content = entry.movie ?? entry.show, let title = content.title else { return nil }
        let imdb = content.ids?.imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }
        let tmdb = content.ids?.tmdb.flatMap { Int($0.value) }
        guard imdb != nil || tmdb != nil else { return nil }
        return MediaItem(kind: isMovie ? .movie : .series, tmdbID: tmdb, imdbID: imdb, title: title, year: content.year)
    }

    // MARK: Watchlist

    /// Puts a title on Plan to Watch, or takes it out of the library. Removing also clears
    /// Simkl's watch history for it, so only call it for titles that are on Plan to Watch.
    public func setPlanToWatch(_ item: MediaItem, on: Bool) async throws {
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = String(tmdb) }
        guard !ids.isEmpty else { return }
        var entry: [String: Any] = ["title": item.title, "ids": ids]
        if let year = item.year { entry["year"] = year }
        if on { entry["to"] = Status.plantowatch.rawValue }
        let body = try JSONSerialization.data(withJSONObject: [item.kind == .movie ? "movies" : "shows": [entry]])
        let path = on ? "/sync/add-to-list" : "/sync/history/remove"
        try await http.send("POST", try URL.build("\(base)\(path)", query: required), headers: try headers(), body: .json(body))
    }

    // MARK: Scrobbling

    /// `action` is start, pause or stop; `progress` 0…100. Simkl marks the title watched on stop above 80%.
    public func scrobble(_ action: TraktClient.ScrobbleAction, item: MediaItem, episode: (season: Int, number: Int)?, progress: Double) async throws {
        let body = try JSONSerialization.data(withJSONObject: Self.scrobblePayload(item: item, episode: episode, progress: progress))
        try await http.send("POST", try URL.build("\(base)/scrobble/\(action.rawValue)", query: required), headers: try headers(), body: .json(body))
    }

    static func scrobblePayload(item: MediaItem, episode: (season: Int, number: Int)?, progress: Double) -> [String: Any] {
        var ids: [String: Any] = [:]
        if let imdb = item.imdbID { ids["imdb"] = imdb }
        if let tmdb = item.tmdbID { ids["tmdb"] = tmdb }
        var payload: [String: Any] = ["progress": (max(0, min(100, progress)) * 100).rounded() / 100]
        if let episode, item.kind == .series {
            payload["show"] = ["title": item.title, "ids": ids]
            payload["episode"] = ["season": episode.season, "number": episode.number]
        } else {
            payload["movie"] = ["title": item.title, "ids": ids]
        }
        return payload
    }
}
