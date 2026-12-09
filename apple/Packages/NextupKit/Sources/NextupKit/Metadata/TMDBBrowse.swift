import Foundation

/// How TMDB's discover endpoint orders titles (the server sorts, so paging stays correct).
public enum DiscoverSort: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case popularity, rating, newest, oldest

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .popularity: return "Popularity"
        case .rating: return "Rating"
        case .newest: return "Newest"
        case .oldest: return "Oldest"
        }
    }
}

/// The filters of a TMDB discover page: Discover's TMDB source, a genre, a studio or a network.
public struct DiscoverFilter: Codable, Hashable, Sendable {
    public var kind: MediaKind
    public var sort: DiscoverSort
    public var genreID: Int?
    /// Original language, ISO 639-1 ("ja").
    public var language: String?
    /// Movies under two hours.
    public var shortRuntime: Bool
    public var companyID: Int?
    public var networkID: Int?

    public init(kind: MediaKind = .movie, sort: DiscoverSort = .popularity, genreID: Int? = nil, language: String? = nil,
                shortRuntime: Bool = false, companyID: Int? = nil, networkID: Int? = nil) {
        self.kind = kind
        self.sort = sort
        self.genreID = genreID
        self.language = language
        self.shortRuntime = shortRuntime
        self.companyID = companyID
        self.networkID = networkID
    }

    /// Path and query for `/discover/{movie|tv}`.
    func request(page: Int, today: Date = Date()) -> (path: String, query: [String: String]) {
        let movie = kind == .movie
        let dateField = movie ? "primary_release_date" : "first_air_date"
        var q: [String: String] = ["page": String(page), "include_adult": "false"]
        switch sort {
        case .popularity:
            q["sort_by"] = "popularity.desc"
        case .rating:
            q["sort_by"] = "vote_average.desc"
            q["vote_count.gte"] = "300"
        case .newest:
            q["sort_by"] = "\(dateField).desc"
            q["\(dateField).lte"] = TMDBClient.dateFormatter.string(from: today)
            q["vote_count.gte"] = "10"
        case .oldest:
            q["sort_by"] = "\(dateField).asc"
            q["vote_count.gte"] = "50"
        }
        if let genreID { q["with_genres"] = String(genreID) }
        if let language, !language.isEmpty { q["with_original_language"] = language }
        if shortRuntime && movie { q["with_runtime.lte"] = "120" }
        if let companyID { q["with_companies"] = String(companyID) }
        if let networkID, !movie { q["with_networks"] = String(networkID) }
        return ("/discover/\(movie ? "movie" : "tv")", q)
    }
}

/// One page of a browse grid.
public struct BrowsePage: Sendable {
    public var items: [MediaItem]
    public var hasMore: Bool

    public init(items: [MediaItem], hasMore: Bool) {
        self.items = items
        self.hasMore = hasMore
    }
}

/// A person's page: who they are and everything they appear in or made.
public struct PersonDetail: Hashable, Sendable {
    public var ref: TMDBRef
    public var biography: String
    public var knownFor: String?
    public var birthday: Date?
    public var deathday: Date?
    public var placeOfBirth: String?
    public var imdbID: String?
    /// Every title, most popular first, with the person's role in it.
    public var credits: [PersonCredit]
    /// Their best-known work in their main department, most voted first, for the Known For row.
    public var knownForCredits: [PersonCredit] = []
}

public struct PersonCredit: Identifiable, Hashable, Sendable {
    public var item: MediaItem
    /// "Character name" for cast, "Director, Writer" for crew.
    public var role: String
    public var popularity: Double
    public var id: String { item.id }
}

/// A franchise ("The Lord of the Rings Collection") and its films in release order.
public struct CollectionDetail: Hashable, Sendable {
    public var ref: TMDBRef
    public var overview: String
    public var parts: [MediaItem]
}

extension TMDBClient {
    /// TMDB discover, sorted and filtered by the server.
    public func discover(_ filter: DiscoverFilter, page: Int = 1) async throws -> BrowsePage {
        let request = filter.request(page: page)
        let response: Page<Title> = try await get(request.path, request.query)
        let items = response.results.compactMap { $0.item(defaultKind: filter.kind) }
        return BrowsePage(items: items, hasMore: page < min(response.total_pages ?? 1, 500))
    }

    /// One page of a fixed list (Trending, Popular, Top Rated…).
    public func listPage(_ list: ListKind, page: Int) async throws -> BrowsePage {
        let response: Page<Title> = try await get(list.path, ["page": String(page)])
        let items = response.results.compactMap { $0.item(defaultKind: list.kind) }
        return BrowsePage(items: items, hasMore: page < min(response.total_pages ?? 1, 500))
    }

    /// Today's most watched movies and shows together, for the Top 10 row.
    public func trendingToday() async throws -> [MediaItem] {
        let response: Page<Title> = try await get("/trending/all/day", [:])
        return response.results.compactMap { $0.item(defaultKind: nil) }
    }

    /// This week's most watched movies and shows, for the featured carousel.
    public func trendingThisWeek() async throws -> [MediaItem] {
        let response: Page<Title> = try await get("/trending/all/week", [:])
        return response.results.compactMap { $0.item(defaultKind: nil) }
    }

    /// The genres TMDB knows for movies or shows, in the app language.
    public func genres(kind: MediaKind) async throws -> [TMDBRef] {
        struct Response: Decodable { struct G: Decodable { let id: Int; let name: String }; let genres: [G] }
        let response: Response = try await get("/genre/\(kind.tmdbPath)/list", [:])
        return response.genres.map { TMDBRef(id: $0.id, name: $0.name) }
    }

    public func person(id: Int) async throws -> PersonDetail {
        struct Credit: Decodable {
            let id: Int
            let media_type: String?
            let title: String?
            let name: String?
            let overview: String?
            let poster_path: String?
            let backdrop_path: String?
            let release_date: String?
            let first_air_date: String?
            let vote_average: Double?
            let popularity: Double?
            let character: String?
            let job: String?
            let department: String?
            let episode_count: Int?
            let order: Int?
            let vote_count: Int?
            let genre_ids: [Int]?

            var title_: TMDBClient.Title {
                TMDBClient.Title(id: id, media_type: media_type, title: title, name: name, overview: overview, poster_path: poster_path,
                      backdrop_path: backdrop_path, release_date: release_date, first_air_date: first_air_date,
                      vote_average: vote_average)
            }
        }
        struct Credits: Decodable { let cast: [Credit]?; let crew: [Credit]? }
        struct Raw: Decodable {
            let id: Int
            let name: String
            let biography: String?
            let known_for_department: String?
            let birthday: String?
            let deathday: String?
            let place_of_birth: String?
            let profile_path: String?
            let imdb_id: String?
            let combined_credits: Credits?
        }
        let raw: Raw = try await get("/person/\(id)", ["append_to_response": "combined_credits"])
        let cast = raw.combined_credits?.cast ?? []
        let crew = raw.combined_credits?.crew ?? []
        let entries = cast.map { KnownForEntry(title: $0.title_, role: $0.character ?? "", department: "Acting",
                                               voteCount: $0.vote_count ?? 0, genreIDs: $0.genre_ids ?? [], popularity: $0.popularity ?? 0,
                                               episodeCount: $0.episode_count, order: $0.order, isCast: true) }
            + crew.map { KnownForEntry(title: $0.title_, role: $0.job ?? "", department: $0.department ?? "",
                                       voteCount: $0.vote_count ?? 0, genreIDs: $0.genre_ids ?? [], popularity: $0.popularity ?? 0,
                                       episodeCount: $0.episode_count) }
        let famous = (try? await tmdbKnownFor(personID: raw.id, name: raw.name)) ?? []
        let knownFor = Self.knownFor(entries, department: raw.known_for_department, famous: famous)
        return PersonDetail(
            ref: TMDBRef(id: raw.id, name: raw.name, imageURL: Self.image(raw.profile_path, "h632")),
            biography: raw.biography ?? "",
            knownFor: raw.known_for_department,
            birthday: raw.birthday.flatMap(Self.dateFormatter.date(from:)),
            deathday: raw.deathday.flatMap(Self.dateFormatter.date(from:)),
            placeOfBirth: raw.place_of_birth,
            imdbID: raw.imdb_id,
            credits: Self.mergeCredits(entries, department: raw.known_for_department),
            knownForCredits: knownFor
        )
    }

    struct KnownForEntry {
        var title: Title
        var role: String
        var department: String
        var voteCount: Int
        var genreIDs: [Int]
        var popularity: Double = 0
        var episodeCount: Int? = nil
        /// Billing position in a film's cast (0 is the lead).
        var order: Int? = nil
        var isCast = false
        var appearanceFree: Bool { genreIDs.allSatisfy { !TMDBClient.appearanceGenres.contains($0) } }
        /// Playing themselves ("Self", "Himself", "Self - Guest"): talk shows, award shows, making-ofs.
        var asSelf: Bool {
            let role = self.role.lowercased().trimmingCharacters(in: .whitespaces)
            return ["self", "himself", "herself", "themselves", "themself"].contains { role == $0 || role.hasPrefix($0 + " ") }
        }
        /// A guest spot rather than work: as themselves, or on a talk show, news or reality TV.
        var isAppearance: Bool { asSelf || !appearanceFree }
    }

    /// TMDB's genres for talk shows, news and reality TV: guest spots there are not what anyone is known for.
    static let appearanceGenres: Set<Int> = [10763, 10764, 10767]

    /// Jobs that make a title someone's own work.
    static let authorJobs: Set<String> = ["Creator", "Director", "Screenplay", "Writer", "Story", "Novel", "Original Story",
                                          "Author", "Characters", "Teleplay", "Comic Book", "Book"]

    /// How tightly a credit ties the person to the title: 0 for their own work (created, directed or
    /// wrote it, a film lead, a series regular or a show's host), 1 for a big part (supporting film
    /// role, recurring on a show, running a show as its executive producer), nil for passing through
    /// (one-off voice roles, minor parts, guest spots).
    static func centrality(_ entry: KnownForEntry) -> Int? {
        let isTV = entry.title.media_type == "tv"
        let episodes = entry.episodeCount ?? 0
        if entry.isCast {
            if entry.asSelf || !entry.appearanceFree {
                // The host or star of their own show counts; guests drop out. Talk shows and news
                // need many more episodes, since frequent guests come back a few times.
                guard isTV else { return nil }
                let talk = entry.genreIDs.contains(10767) || entry.genreIDs.contains(10763)
                return episodes >= (talk ? 20 : 8) ? 0 : nil
            }
            if isTV { return episodes >= 8 ? 0 : episodes >= 5 ? 1 : nil }
            guard let order = entry.order else { return nil }
            return order <= 2 ? 0 : order <= 5 ? 1 : nil
        }
        let job = entry.role
        if job == "Creator" { return 0 }
        if authorJobs.contains(job) { return !isTV || episodes >= 3 ? 0 : nil }
        if job == "Executive Producer" || job == "Producer" || job == "Showrunner" {
            return isTV ? (episodes >= 6 ? 1 : nil) : (entry.department == "Production" ? 1 : nil)
        }
        return nil
    }

    /// The titles people think of for someone: only work tightly tied to them (`centrality`), their
    /// own work and lead roles first; within that, the titles TMDB itself lists them as known for
    /// (`famous`), then the most voted. Roles in one title are joined.
    static func knownFor(_ entries: [KnownForEntry], department: String?, famous: [Int] = [], limit: Int = 12) -> [PersonCredit] {
        var order: [String] = []
        var merged: [String: (credit: PersonCredit, tier: Int, votes: Int, famous: Int)] = [:]
        for entry in entries {
            guard let tier = centrality(entry),
                  let item = entry.title.item(defaultKind: nil), !item.title.isEmpty else { continue }
            let role = entry.role.trimmingCharacters(in: .whitespaces)
            let fame = famous.firstIndex(of: entry.title.id) ?? Int.max
            if var existing = merged[item.id] {
                if !role.isEmpty, !existing.credit.role.components(separatedBy: ", ").contains(role) {
                    existing.credit.role = existing.credit.role.isEmpty ? role : existing.credit.role + ", " + role
                }
                existing.tier = min(existing.tier, tier)
                existing.votes = max(existing.votes, entry.voteCount)
                merged[item.id] = existing
            } else {
                order.append(item.id)
                merged[item.id] = (PersonCredit(item: item, role: role, popularity: Double(entry.voteCount)), tier, entry.voteCount, fame)
            }
        }
        return order.enumerated()
            .compactMap { offset, id in merged[id].map { (offset, $0) } }
            .sorted { a, b in
                if a.1.tier != b.1.tier { return a.1.tier < b.1.tier }
                if a.1.famous != b.1.famous { return a.1.famous < b.1.famous }
                if a.1.votes != b.1.votes { return a.1.votes > b.1.votes }
                return a.0 < b.0
            }
            .prefix(limit)
            .map { $0.1.credit }
    }

    /// The ids of the titles TMDB shows under a person's name in its own search ("Known for"),
    /// which follow what people watch them in.
    func tmdbKnownFor(personID: Int, name: String) async throws -> [Int] {
        struct Hit: Decodable { struct Known: Decodable { let id: Int }; let id: Int; let known_for: [Known]? }
        let response: Page<Hit> = try await get("/search/person", ["query": name, "include_adult": "false"], cacheFor: 86_400)
        return response.results.first { $0.id == personID }?.known_for?.map(\.id) ?? []
    }

    /// One entry per title, roles joined, untitled entries left out. Work in the person's main
    /// department comes first, then their other work, then guest appearances (as themselves, or on
    /// talk shows, news and reality TV); each group most voted first, so a director's films lead
    /// rather than the late-night shows that TMDB counts as most popular.
    static func mergeCredits(_ entries: [KnownForEntry], department: String?) -> [PersonCredit] {
        func rank(_ entry: KnownForEntry) -> Int {
            if entry.isAppearance { return 2 }
            return entry.department == department ? 0 : 1
        }
        var order: [String] = []
        var merged: [String: (credit: PersonCredit, rank: Int, votes: Int)] = [:]
        for entry in entries {
            guard let item = entry.title.item(defaultKind: nil), !item.title.isEmpty else { continue }
            let role = entry.role.trimmingCharacters(in: .whitespaces)
            if var existing = merged[item.id] {
                if !role.isEmpty, !existing.credit.role.components(separatedBy: ", ").contains(role) {
                    existing.credit.role = existing.credit.role.isEmpty ? role : existing.credit.role + ", " + role
                }
                existing.credit.popularity = max(existing.credit.popularity, entry.popularity)
                existing.rank = min(existing.rank, rank(entry))
                existing.votes = max(existing.votes, entry.voteCount)
                merged[item.id] = existing
            } else {
                order.append(item.id)
                merged[item.id] = (PersonCredit(item: item, role: role, popularity: entry.popularity), rank(entry), entry.voteCount)
            }
        }
        return order.enumerated()
            .compactMap { offset, id in merged[id].map { (offset, $0) } }
            .sorted { a, b in
                if a.1.rank != b.1.rank { return a.1.rank < b.1.rank }
                if a.1.votes != b.1.votes { return a.1.votes > b.1.votes }
                if a.1.credit.popularity != b.1.credit.popularity { return a.1.credit.popularity > b.1.credit.popularity }
                return a.0 < b.0
            }
            .map { $0.1.credit }
    }

    public func collection(id: Int) async throws -> CollectionDetail {
        struct Raw: Decodable {
            let id: Int
            let name: String
            let overview: String?
            let backdrop_path: String?
            let parts: [Title]
        }
        let raw: Raw = try await get("/collection/\(id)", [:])
        let parts = raw.parts.compactMap { $0.item(defaultKind: .movie) }
            .sorted { ($0.year ?? Int.max) < ($1.year ?? Int.max) }
        return CollectionDetail(ref: TMDBRef(id: raw.id, name: raw.name, imageURL: Self.image(raw.backdrop_path, "w1280")),
                                overview: raw.overview ?? "", parts: parts)
    }
}

extension TMDBClient {
    /// Fills in posters, backdrops, synopsis and rating for titles that arrive bare (Trakt lists),
    /// in parallel, for the first `limit` titles with a TMDB id. Titles that fail stay as they were.
    public func withArtwork(_ items: [MediaItem], limit: Int = 40) async -> [MediaItem] {
        guard isConfigured else { return items }
        var result = items
        await withTaskGroup(of: (Int, MediaItem?).self) { group in
            for (index, item) in items.enumerated().prefix(limit) where item.posterURL == nil {
                guard let id = item.tmdbID else { continue }
                group.addTask {
                    let raw: Title? = try? await self.get("/\(item.kind.tmdbPath)/\(id)", [:])
                    return (index, raw?.item(defaultKind: item.kind))
                }
            }
            for await (index, found) in group {
                guard let found else { continue }
                result[index].posterURL = found.posterURL
                result[index].backdropURL = found.backdropURL
                if result[index].overview.isEmpty { result[index].overview = found.overview }
                if result[index].rating == nil { result[index].rating = found.rating }
                if result[index].year == nil { result[index].year = found.year }
            }
        }
        return result
    }
}

/// Where a title can be watched in one region (TMDB's data, from JustWatch).
public struct WatchProviders: Hashable, Sendable {
    public struct Group: Hashable, Sendable, Identifiable {
        public var title: String
        public var providers: [TMDBRef]
        public var id: String { title }
    }
    /// TMDB's page for the title's providers (links on to each service).
    public var link: URL?
    public var groups: [Group]
    public var isEmpty: Bool { groups.allSatisfy(\.providers.isEmpty) }
}

extension TMDBClient {
    /// Streaming, free, rent and buy options in `region` (ISO 3166-1, "ES"), falling back to the US.
    public func watchProviders(kind: MediaKind, tmdbID: Int, region: String) async throws -> WatchProviders? {
        struct Provider: Decodable { let provider_id: Int; let provider_name: String; let logo_path: String? }
        struct Country: Decodable {
            let link: String?
            let flatrate: [Provider]?
            let free: [Provider]?
            let ads: [Provider]?
            let rent: [Provider]?
            let buy: [Provider]?
        }
        struct Response: Decodable { let results: [String: Country] }
        let response: Response = try await get("/\(kind.tmdbPath)/\(tmdbID)/watch/providers", [:])
        guard let country = response.results[region.uppercased()] ?? response.results["US"] else { return nil }
        func refs(_ list: [Provider]?) -> [TMDBRef] {
            (list ?? []).map { TMDBRef(id: $0.provider_id, name: $0.provider_name, imageURL: Self.image($0.logo_path, "w92")) }
        }
        let groups = [
            WatchProviders.Group(title: "Stream", providers: refs(country.flatrate)),
            WatchProviders.Group(title: "Free", providers: refs(country.free) + refs(country.ads)),
            WatchProviders.Group(title: "Rent", providers: refs(country.rent)),
            WatchProviders.Group(title: "Buy", providers: refs(country.buy)),
        ].filter { !$0.providers.isEmpty }
        return WatchProviders(link: country.link.flatMap(URL.init(string:)), groups: groups)
    }
}
