import Foundation

/// Where a score comes from. The user picks which ones show and in what order.
public enum RatingSource: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case imdb, rottenTomatoes, rottenTomatoesAudience, metacritic, metacriticUser, letterboxd, trakt, tmdb

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .imdb: return "IMDb"
        case .rottenTomatoes: return "Rotten Tomatoes (Critics)"
        case .rottenTomatoesAudience: return "Rotten Tomatoes (Audience)"
        case .metacritic: return "Metacritic (Critics)"
        case .metacriticUser: return "Metacritic (Users)"
        case .letterboxd: return "Letterboxd"
        case .trakt: return "Trakt"
        case .tmdb: return "TMDB"
        }
    }

    /// Short label for the chip on the title page.
    public var shortTitle: String {
        switch self {
        case .imdb: return "IMDb"
        case .rottenTomatoes: return "Tomatometer"
        case .rottenTomatoesAudience: return "Popcorn"
        case .metacritic: return "Metascore"
        case .metacriticUser: return "MC Users"
        case .letterboxd: return "Letterboxd"
        case .trakt: return "Trakt"
        case .tmdb: return "TMDB"
        }
    }

    /// Which services can supply it: OMDb has only IMDb, the Tomatometer and the Metascore.
    public var providers: String {
        switch self {
        case .imdb, .rottenTomatoes, .metacritic: return "OMDb or MDBList"
        case .tmdb: return "TMDB"
        default: return "MDBList"
        }
    }
}

public struct Rating: Codable, Hashable, Sendable, Identifiable {
    public var source: RatingSource
    /// 0…100, to compare and colour scores from different scales.
    public var score: Double
    /// As the service writes it: "7.8", "93%", "74", "3.9".
    public var display: String
    public var votes: Int?
    /// Rotten Tomatoes' own designation: Certified Fresh on the Tomatometer, Verified Hot on the
    /// Popcornmeter. Only ever set from Rotten Tomatoes' data, never worked out from the score.
    public var certified: Bool
    public var id: RatingSource { source }

    public init(source: RatingSource, score: Double, display: String, votes: Int? = nil, certified: Bool = false) {
        self.source = source
        self.score = score
        self.display = display
        self.votes = votes
        self.certified = certified
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(RatingSource.self, forKey: .source)
        score = try c.decode(Double.self, forKey: .score)
        display = try c.decode(String.self, forKey: .display)
        votes = try c.decodeIfPresent(Int.self, forKey: .votes)
        certified = try c.decodeIfPresent(Bool.self, forKey: .certified) ?? false
    }

    /// Fresh / Hot at 60% and up, Rotten / Stale at 59% and below (Rotten Tomatoes' rule).
    public var isFresh: Bool { score >= 60 }

    /// Rotten Tomatoes and Metacritic call 60 and up good; below 40 is poor.
    public var tier: Tier { score >= 60 ? .good : score >= 40 ? .mixed : .poor }
    public enum Tier: Sendable { case good, mixed, poor }
}

// MARK: - OMDb

/// OMDb (https://www.omdbapi.com) with the user's free key: IMDb, Rotten Tomatoes and Metacritic.
public struct OMDbClient: Sendable {
    let key: @Sendable () -> String?
    let http: HTTPClient

    public init(http: HTTPClient = .shared, key: @escaping @Sendable () -> String?) {
        self.http = http
        self.key = key
    }

    public var isConfigured: Bool { !(key()?.isEmpty ?? true) }

    struct Response: Decodable {
        struct Entry: Decodable { let Source: String; let Value: String }
        let imdbRating: String?
        let imdbVotes: String?
        let Metascore: String?
        let Ratings: [Entry]?
    }

    public func ratings(imdbID: String, cacheFor maxAge: TimeInterval) async throws -> [Rating] {
        guard let key = key()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw HTTPError.notConfigured("OMDb")
        }
        let url = try URL.build("https://www.omdbapi.com/", query: ["i": imdbID, "apikey": key, "tomatoes": "true"])
        return Self.parse(try await http.json(Response.self, "GET", url, cacheFor: maxAge))
    }

    static func parse(_ response: Response) -> [Rating] {
        var out: [Rating] = []
        for entry in response.Ratings ?? [] {
            let value = entry.Value.trimmingCharacters(in: .whitespaces)
            switch entry.Source {
            case "Internet Movie Database":
                if let n = Double(value.split(separator: "/").first ?? "") {
                    out.append(Rating(source: .imdb, score: n * 10, display: Self.trim(n), votes: Self.int(response.imdbVotes)))
                }
            case "Rotten Tomatoes":
                if let n = Double(value.replacingOccurrences(of: "%", with: "")) {
                    out.append(Rating(source: .rottenTomatoes, score: n, display: "\(Int(n))%"))
                }
            case "Metacritic":
                if let n = Double(value.split(separator: "/").first ?? "") {
                    out.append(Rating(source: .metacritic, score: n, display: "\(Int(n))"))
                }
            default: break
            }
        }
        // Series answers often leave Ratings empty but still carry the IMDb score.
        if !out.contains(where: { $0.source == .imdb }), let n = Double(response.imdbRating ?? "") {
            out.append(Rating(source: .imdb, score: n * 10, display: Self.trim(n), votes: Self.int(response.imdbVotes)))
        }
        if !out.contains(where: { $0.source == .metacritic }), let n = Double(response.Metascore ?? "") {
            out.append(Rating(source: .metacritic, score: n, display: "\(Int(n))"))
        }
        return out
    }

    static func trim(_ n: Double) -> String { n == n.rounded() ? String(format: "%.0f", n) : String(format: "%.1f", n) }
    static func int(_ s: String?) -> Int? { s.flatMap { Int($0.replacingOccurrences(of: ",", with: "")) } }
}

// MARK: - MDBList ratings

extension MDBListClient {
    struct RatingsResponse: Decodable {
        struct Entry: Decodable { let source: String; let value: Double?; let score: Double?; let votes: Int? }
        /// A keyword is a plain string or an object with a `name`.
        struct Keyword: Decodable {
            let name: String?
            init(from decoder: Decoder) throws {
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    name = text
                } else {
                    struct Named: Decodable { let name: String? }
                    name = (try? Named(from: decoder))?.name
                }
            }
        }
        let ratings: [Entry]?
        /// Holds Rotten Tomatoes' designations: `certified-fresh` and `certified-hot` (Verified Hot).
        let keywords: [Keyword]?
    }

    /// Every score MDBList gathers for a title (IMDb, Rotten Tomatoes both ways, Metacritic both ways,
    /// Letterboxd, Trakt, TMDB).
    public func ratings(imdbID: String, kind: MediaKind, cacheFor maxAge: TimeInterval) async throws -> [Rating] {
        let path = "/imdb/\(kind == .series ? "show" : "movie")/\(imdbID)"
        let response = try await http.json(RatingsResponse.self, "GET", try url(path), cacheFor: maxAge)
        return Self.parse(response)
    }

    static func parse(_ response: RatingsResponse) -> [Rating] {
        let keywords = Set((response.keywords ?? []).compactMap { $0.name?.lowercased().split(separator: ".").last.map(String.init) })
        let certifiedFresh = keywords.contains("certified-fresh"), verifiedHot = keywords.contains("certified-hot")
        return (response.ratings ?? []).compactMap { entry in
            guard let value = entry.value, value > 0 else { return nil }
            let votes = entry.votes.flatMap { $0 > 0 ? $0 : nil }
            switch entry.source.lowercased() {
            case "imdb": return Rating(source: .imdb, score: entry.score ?? value * 10, display: OMDbClient.trim(value), votes: votes)
            case "tomatoes": return Rating(source: .rottenTomatoes, score: value, display: "\(Int(value))%", votes: votes,
                                           certified: certifiedFresh)
            case "popcorn", "tomatoesaudience": return Rating(source: .rottenTomatoesAudience, score: value, display: "\(Int(value))%",
                                                              votes: votes, certified: verifiedHot)
            case "metacritic": return Rating(source: .metacritic, score: value, display: "\(Int(value))", votes: votes)
            case "metacriticuser": return Rating(source: .metacriticUser, score: entry.score ?? value * 10, display: OMDbClient.trim(value), votes: votes)
            case "letterboxd": return Rating(source: .letterboxd, score: entry.score ?? value * 20, display: OMDbClient.trim(value), votes: votes)
            case "trakt": return Rating(source: .trakt, score: entry.score ?? value, display: "\(Int(value))%", votes: votes)
            case "tmdb": return Rating(source: .tmdb, score: entry.score ?? value, display: "\(Int(value))%", votes: votes)
            default: return nil
            }
        }
    }
}

// MARK: - Store

/// Gathers scores from every service the user set up, once per title. Answers sit in the shared
/// response cache (memory and disk): a week for titles over a year old, a day for new ones, since
/// fresh releases still move. When OMDb's daily limit runs out it is left alone until tomorrow.
public actor RatingsStore {
    public static let shared = RatingsStore()

    private var omdbPausedUntil: Date?

    public init() {}

    public static func maxAge(year: Int?) -> TimeInterval {
        let current = Calendar.current.component(.year, from: Date())
        guard let year, year < current - 1 else { return 24 * 3600 }
        return 7 * 24 * 3600
    }

    /// All the scores found, one per source; MDBList wins where both services know a source.
    public func ratings(for item: MediaItem, omdb: OMDbClient?, mdblist: MDBListClient?) async -> [Rating] {
        guard let imdb = item.imdbID, imdb.hasPrefix("tt") else { return Self.tmdbOnly(item) }
        let age = Self.maxAge(year: item.year)
        let useOMDb = omdb?.isConfigured == true && (omdbPausedUntil.map { $0 < Date() } ?? true)

        async let fromMDB = Self.fetchMDBList(mdblist, imdb: imdb, kind: item.kind, age: age)
        async let fromOMDb = Self.fetchOMDb(useOMDb ? omdb : nil, imdb: imdb, age: age)

        var merged: [RatingSource: Rating] = [:]
        switch await fromOMDb {
        case .success(let list): for r in list { merged[r.source] = r }
        case .failure(let error):
            if case HTTPError.status(let code, let body) = error, code == 401 || code == 429,
               body.localizedCaseInsensitiveContains("limit") {
                omdbPausedUntil = Calendar.current.startOfDay(for: Date()).addingTimeInterval(24 * 3600)
                Log.info("OMDb daily limit reached; paused until tomorrow", "ratings")
            }
        }
        for r in await fromMDB { merged[r.source] = r }
        if merged[.tmdb] == nil, let tmdb = Self.tmdbOnly(item).first { merged[.tmdb] = tmdb }
        return Array(merged.values)
    }

    static func fetchMDBList(_ client: MDBListClient?, imdb: String, kind: MediaKind, age: TimeInterval) async -> [Rating] {
        guard let client, client.isConfigured else { return [] }
        return (try? await client.ratings(imdbID: imdb, kind: kind, cacheFor: age)) ?? []
    }

    static func fetchOMDb(_ client: OMDbClient?, imdb: String, age: TimeInterval) async -> Result<[Rating], Error> {
        guard let client else { return .success([]) }
        do { return .success(try await client.ratings(imdbID: imdb, cacheFor: age)) } catch { return .failure(error) }
    }

    static func tmdbOnly(_ item: MediaItem) -> [Rating] {
        guard let r = item.rating, r > 0 else { return [] }
        return [Rating(source: .tmdb, score: r * 10, display: "\(Int((r * 10).rounded()))%")]
    }

    /// The user's order with switched-off sources removed.
    public static func arrange(_ ratings: [Rating], order: [RatingSource], enabled: Set<RatingSource>) -> [Rating] {
        let full = order + RatingSource.allCases.filter { !order.contains($0) }
        return full.compactMap { source in
            enabled.contains(source) ? ratings.first { $0.source == source } : nil
        }
    }
}
