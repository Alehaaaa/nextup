import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// One list inside a collection folder: an addon catalog, or a TMDB source (Nuvio / Xperience /
/// Flutter app collections file format).
public struct CollectionSource: Hashable, Codable, Sendable {
    /// "addon", "tmdb" or "trakt".
    public var provider: String
    /// The addon's manifest id (addon sources).
    public var addonID: String
    /// "movie" or "series".
    public var type: String
    public var catalogID: String
    public var genre: String?
    public var title: String?
    /// LIST, COLLECTION, COMPANY, NETWORK, DISCOVER, PERSON, DIRECTOR.
    public var tmdbSourceType: String?
    public var tmdbID: Int?
    public var sortBy: String?
    /// Nuvio filter names (withGenres, voteAverageGte…) to string values.
    public var filters: [String: String]

    public init(provider: String = "addon", addonID: String, type: String, catalogID: String, genre: String? = nil,
                title: String? = nil, tmdbSourceType: String? = nil, tmdbID: Int? = nil, sortBy: String? = nil,
                filters: [String: String] = [:]) {
        self.provider = provider
        self.addonID = addonID
        self.type = type
        self.catalogID = catalogID
        self.genre = genre
        self.title = title
        self.tmdbSourceType = tmdbSourceType
        self.tmdbID = tmdbID
        self.sortBy = sortBy
        self.filters = filters
    }

    public var isAddon: Bool { provider == "addon" }
    public var kind: MediaKind { type == "series" ? .series : .movie }
    public var key: String { isAddon ? "\(addonID)|\(type)|\(catalogID)|\(genre ?? "")" : "\(provider)|\(catalogID)" }

    static func parse(_ raw: Any) -> CollectionSource? {
        guard let json = raw as? [String: Any] else { return nil }
        let provider = (string(json["provider"]) ?? "addon").lowercased()
        if provider == "addon" {
            guard let addon = string(json["addonId"]) ?? string(json["addon"]),
                  let catalog = string(json["catalogId"]) ?? string(json["id"]) else { return nil }
            let genre = string(json["genre"])
            return CollectionSource(addonID: addon, type: string(json["type"]) ?? "movie", catalogID: catalog,
                                    genre: genre?.lowercased() == "none" ? nil : genre, title: string(json["title"]))
        }
        let media = (string(json["mediaType"]) ?? "MOVIE").uppercased()
        let type = media == "TV" || media == "SERIES" ? "series" : "movie"
        var filters: [String: String] = [:]
        for (key, value) in (json["filters"] as? [String: Any]) ?? [:] {
            if let text = string(value) { filters[key] = text }
        }
        let tmdbType = string(json["tmdbSourceType"])?.uppercased()
        let tmdbID = int(json["tmdbId"])
        let id = string(json["debrifySourceId"])
            ?? HomeCollection.stableID("\(provider)|\(type)|\(tmdbType ?? "")|\(tmdbID ?? 0)|\(filters.sorted { $0.key < $1.key })")
        return CollectionSource(provider: provider, addonID: provider, type: type, catalogID: id, title: string(json["title"]),
                                tmdbSourceType: tmdbType, tmdbID: tmdbID, sortBy: string(json["sortBy"]), filters: filters)
    }
}

public struct CollectionFolder: Identifiable, Hashable, Codable, Sendable {
    public enum Shape: String, Codable, Sendable { case landscape, portrait, square }

    public var id: String
    public var title: String
    public var hideTitle: Bool
    public var coverURL: URL?
    public var coverEmoji: String?
    public var shape: Shape
    public var sources: [CollectionSource]

    public init(id: String, title: String, hideTitle: Bool = false, coverURL: URL? = nil, coverEmoji: String? = nil,
                shape: Shape = .landscape, sources: [CollectionSource]) {
        self.id = id
        self.title = title
        self.hideTitle = hideTitle
        self.coverURL = coverURL
        self.coverEmoji = coverEmoji
        self.shape = shape
        self.sources = sources
    }
}

/// A titled group of folders that becomes one Home row.
public struct HomeCollection: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var folders: [CollectionFolder]
    public var pinToTop: Bool

    public init(id: String, title: String, folders: [CollectionFolder], pinToTop: Bool = false) {
        self.id = id
        self.title = title
        self.folders = folders
        self.pinToTop = pinToTop
    }

    /// The same 16-character id the Flutter app derives, so imports line up across apps.
    public static func stableID(_ seed: String) -> String {
        #if canImport(CryptoKit)
        let digest = Insecure.SHA1.hash(data: Data(seed.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
        #else
        return String(format: "%016llx", ChannelSchedule.stableHash(seed))
        #endif
    }
}

public enum CollectionParser {
    public enum Failure: LocalizedError {
        case notJSON, noCollections
        public var errorDescription: String? {
            switch self {
            case .notJSON: return "The file is not valid JSON."
            case .noCollections: return "No collections found. Expected a list of collections with \"title\" and \"folders\"."
            }
        }
    }

    /// Accepts a list of collections, `{"collections": [...]}`, one collection, or a bare list of folders.
    public static func parse(_ data: Data) throws -> [HomeCollection] {
        var data = data
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
        guard let decoded = try? JSONSerialization.jsonObject(with: data) else { throw Failure.notJSON }
        var root: [Any]
        if let map = decoded as? [String: Any] {
            if let wrapped = (map["collections"] ?? map["homeCollections"] ?? map["data"]) as? [Any] {
                root = wrapped
            } else if map["folders"] != nil || map["title"] != nil || map["name"] != nil {
                root = [map]
            } else {
                throw Failure.noCollections
            }
        } else if let list = decoded as? [Any] {
            root = list
        } else {
            throw Failure.noCollections
        }
        let looksLikeFolders = !root.isEmpty && root.allSatisfy {
            guard let map = $0 as? [String: Any] else { return false }
            return map["folders"] == nil && (map["catalogSources"] != nil || map["sources"] != nil)
        }
        if looksLikeFolders { root = [["title": "Imported", "folders": root]] }

        var seen = Set<String>()
        let collections = root.compactMap(collection).filter { seen.insert($0.id).inserted }
        guard !collections.isEmpty else { throw Failure.noCollections }
        return collections
    }

    static func collection(_ raw: Any) -> HomeCollection? {
        guard let json = raw as? [String: Any] else { return nil }
        let title = string(json["title"]) ?? string(json["name"]) ?? ""
        let rawFolders = json["folders"] as? [Any]
        if title.isEmpty && rawFolders == nil { return nil }
        let id = string(json["id"]) ?? HomeCollection.stableID(title)
        var seen = Set<String>()
        let folders = (rawFolders ?? []).compactMap { folder($0, collectionID: id) }.filter { seen.insert($0.id).inserted }
        return HomeCollection(id: id, title: title.isEmpty ? "Collection" : title, folders: folders,
                              pinToTop: json["pinToTop"] as? Bool ?? false)
    }

    static func folder(_ raw: Any, collectionID: String) -> CollectionFolder? {
        guard let json = raw as? [String: Any] else { return nil }
        let title = string(json["title"]) ?? string(json["name"]) ?? ""
        var seen = Set<String>()
        var sources: [CollectionSource] = []
        for list in [json["sources"], json["catalogSources"]] {
            for entry in (list as? [Any]) ?? [] {
                if let source = CollectionSource.parse(entry), seen.insert(source.key).inserted { sources.append(source) }
            }
        }
        let shape: CollectionFolder.Shape
        switch (string(json["tileShape"]) ?? "").uppercased() {
        case "PORTRAIT", "POSTER": shape = .portrait
        case "SQUARE": shape = .square
        default: shape = .landscape
        }
        return CollectionFolder(
            id: string(json["id"]) ?? HomeCollection.stableID("\(collectionID)/\(title)"),
            title: title,
            hideTitle: json["hideTitle"] as? Bool ?? false,
            coverURL: (string(json["coverImageUrl"]) ?? string(json["cover"])).flatMap(URL.init(string:)),
            coverEmoji: string(json["coverEmoji"]),
            shape: shape,
            sources: sources
        )
    }
}

private func string(_ value: Any?) -> String? {
    if let text = value as? String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    if let number = value as? NSNumber, !(value is Bool) { return number.stringValue }
    return nil
}

private func int(_ value: Any?) -> Int? {
    if let number = value as? NSNumber { return number.intValue }
    if let text = value as? String { return Int(text) }
    return nil
}

// MARK: Loading a TMDB collection source

extension TMDBClient {
    static let collectionFilterNames: [String: String] = [
        "runtimeGte": "with_runtime.gte", "runtimeLte": "with_runtime.lte",
        "certificationCountry": "certification_country", "certification": "certification",
        "withCast": "with_cast", "withCrew": "with_crew", "withPeople": "with_people",
        "monetization": "with_watch_monetization_types", "withGenres": "with_genres", "withoutGenres": "without_genres",
        "voteAverageGte": "vote_average.gte", "voteAverageLte": "vote_average.lte", "voteCountGte": "vote_count.gte",
        "withOriginalLanguage": "with_original_language", "withOriginCountry": "with_origin_country",
        "withKeywords": "with_keywords", "withoutKeywords": "without_keywords",
        "withCompanies": "with_companies", "withoutCompanies": "without_companies", "withNetworks": "with_networks",
        "watchRegion": "watch_region", "withWatchProviders": "with_watch_providers",
        "withoutWatchProviders": "without_watch_providers",
    ]

    /// The /discover query a DISCOVER, COMPANY or NETWORK source asks for, as the Flutter app builds it.
    public static func discoverQuery(_ source: CollectionSource, page: Int, today: Date = Date()) -> (path: String, query: [String: String]) {
        let tv = source.kind == .series || source.tmdbSourceType == "NETWORK"
        var sort = source.sortBy ?? "popularity.desc"
        if sort == "original" { sort = "popularity.desc" }
        sort = tv ? sort.replacingOccurrences(of: "primary_release_date", with: "first_air_date")
                  : sort.replacingOccurrences(of: "first_air_date", with: "primary_release_date")
        var query = ["page": String(page), "sort_by": sort]
        let movieOnly: Set<String> = ["certification_country", "certification", "with_cast", "with_crew", "with_people"]
        for (key, value) in source.filters where !value.isEmpty {
            let name: String?
            switch key {
            case "releaseDateGte": name = tv ? "first_air_date.gte" : "primary_release_date.gte"
            case "releaseDateLte": name = tv ? "first_air_date.lte" : "primary_release_date.lte"
            case "year": name = tv ? "first_air_date_year" : "primary_release_year"
            default: name = collectionFilterNames[key]
            }
            if let name, !(tv && movieOnly.contains(name)) { query[name] = value }
        }
        if source.tmdbSourceType == "COMPANY", let id = source.tmdbID { query["with_companies"] = String(id) }
        if source.tmdbSourceType == "NETWORK", let id = source.tmdbID {
            query["with_networks"] = String(id)
            if query["first_air_date.lte"] == nil {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd"
                query["first_air_date.lte"] = formatter.string(from: today)
            }
            query["with_status"] = "0|3|4"
        }
        if query.keys.contains(where: { ["with_watch_providers", "without_watch_providers", "with_watch_monetization_types"].contains($0) }),
           query["watch_region"] == nil {
            query["watch_region"] = "US"
        }
        if query["with_watch_providers"] != nil, query["with_watch_monetization_types"] == nil {
            query["with_watch_monetization_types"] = "flatrate|free|ads|rent|buy"
        }
        return ("/discover/\(tv ? "tv" : "movie")", query)
    }

    /// One page of a TMDB collection source.
    public func collectionSourcePage(_ source: CollectionSource, page: Int) async throws -> BrowsePage {
        let kind = source.tmdbSourceType ?? "DISCOVER"
        switch kind {
        case "DISCOVER", "COMPANY", "NETWORK":
            let request = Self.discoverQuery(source, page: page)
            let tv = request.path.hasSuffix("/tv")
            let response: Page<Title> = try await get(request.path, request.query)
            return BrowsePage(items: response.results.compactMap { $0.item(defaultKind: tv ? .series : .movie) },
                              hasMore: page < min(response.total_pages ?? 1, 500))
        case "LIST":
            guard let id = source.tmdbID else { return BrowsePage(items: [], hasMore: false) }
            struct ListPage: Decodable { let items: [Title]?; let total_pages: Int? }
            let response: ListPage = try await get("/list/\(id)", ["page": String(page)])
            return BrowsePage(items: (response.items ?? []).compactMap { $0.item(defaultKind: source.kind) },
                              hasMore: page < (response.total_pages ?? 1))
        case "COLLECTION":
            guard let id = source.tmdbID, page == 1 else { return BrowsePage(items: [], hasMore: false) }
            return BrowsePage(items: try await collection(id: id).parts, hasMore: false)
        case "PERSON", "DIRECTOR":
            guard let id = source.tmdbID, page == 1 else { return BrowsePage(items: [], hasMore: false) }
            let credits = try await person(id: id).credits
            let chosen = kind == "DIRECTOR" ? credits.filter { $0.role.contains("Director") } : credits
            return BrowsePage(items: chosen.map(\.item), hasMore: false)
        default:
            return BrowsePage(items: [], hasMore: false)
        }
    }
}
