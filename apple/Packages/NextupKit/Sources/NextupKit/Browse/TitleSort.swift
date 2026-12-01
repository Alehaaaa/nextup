import Foundation

/// Sorting for lists the app already holds (catalog pages, watchlists, Continue Watching,
/// a person's credits). TMDB discover pages sort on the server with `DiscoverSort` instead.
public enum TitleSort: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    /// The list's own order: the catalog's, most recent first for Continue Watching, most popular for credits.
    case standard
    case ratingHigh, ratingLow
    case newest, oldest
    case az, za

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .standard: return "Default"
        case .ratingHigh: return "Rating: High to Low"
        case .ratingLow: return "Rating: Low to High"
        case .newest: return "Newest"
        case .oldest: return "Oldest"
        case .az: return "A to Z"
        case .za: return "Z to A"
        }
    }

    /// Stable: equal titles keep the list's order, and titles missing the sort key go last.
    public func apply(_ items: [MediaItem]) -> [MediaItem] {
        guard self != .standard else { return items }
        let indexed = Array(items.enumerated())
        func ordered(_ key: (MediaItem) -> Double?, descending: Bool) -> [MediaItem] {
            indexed.sorted { a, b in
                switch (key(a.element), key(b.element)) {
                case let (x?, y?) where x != y: return descending ? x > y : x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return a.offset < b.offset
                }
            }.map(\.element)
        }
        switch self {
        case .standard: return items
        case .ratingHigh: return ordered({ $0.rating }, descending: true)
        case .ratingLow: return ordered({ $0.rating }, descending: false)
        case .newest: return ordered({ $0.year.map(Double.init) }, descending: true)
        case .oldest: return ordered({ $0.year.map(Double.init) }, descending: false)
        case .az, .za:
            let sorted = indexed.sorted { a, b in
                let order = a.element.title.localizedStandardCompare(b.element.title)
                if order == .orderedSame { return a.offset < b.offset }
                return self == .az ? order == .orderedAscending : order == .orderedDescending
            }
            return sorted.map(\.element)
        }
    }
}

/// Movies, shows or both: the Type filter on browse pages and Downloads.
public enum KindFilter: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case all, movies, shows

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .movies: return "Movies"
        case .shows: return "Shows"
        }
    }

    public func includes(_ kind: MediaKind) -> Bool {
        switch self {
        case .all: return true
        case .movies: return kind == .movie
        case .shows: return kind == .series
        }
    }
}

/// The order of Home rows: the user's arrangement first, rows they have never arranged after it
/// in their default order, so a newly installed addon's rows show up at the end.
public enum HomeArrangement {
    public static func arrange(_ ids: [String], order: [String]) -> [String] {
        var rank: [String: Int] = [:]
        for (index, id) in order.enumerated() where rank[id] == nil { rank[id] = index }
        return ids.enumerated().sorted { a, b in
            switch (rank[a.element], rank[b.element]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// After a move in the editor: the full visible order, keeping ids the editor didn't show
    /// (a signed-out tracker's rows, a disabled addon) in their old relative place at the end.
    public static func save(_ visible: [String], previous: [String]) -> [String] {
        let shown = Set(visible)
        return visible + previous.filter { !shown.contains($0) }
    }
}
