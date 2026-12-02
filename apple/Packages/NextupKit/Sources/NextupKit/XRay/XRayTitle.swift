import Foundation

/// Prime Video X-Ray for one movie: who is on screen in each scene, on Amazon's timeline.
///
/// The data comes from "Scene-level movie data from Amazon X-Ray in the US market combined with IMDb"
/// (Zenodo, doi:10.5281/zenodo.17659734, CC BY 4.0), built with xray-collector. It covers 3,265
/// movies on Amazon US. Each file also carries the timing (not the text) of Amazon's subtitles, which
/// `XRaySync` uses to line any other release of the movie up with Amazon's timeline.
public struct XRayTitle: Hashable, Sendable {
    public struct Person: Hashable, Sendable, Identifiable {
        /// IMDb name id, such as nm0005493.
        public var id: String
        public var name: String
        public var character: String?

        public init(id: String, name: String, character: String? = nil) {
            self.id = id
            self.name = name
            self.character = character
        }
    }

    public struct Appearance: Hashable, Sendable {
        /// Index into `cast`.
        public var person: Int
        /// Amazon time (seconds) at which the person first appears in the scene.
        public var at: Double
    }

    public struct Song: Hashable, Sendable, Identifiable {
        public var id: String { title + "·" + (artist ?? "") }
        public var title: String
        public var artist: String?

        public init(title: String, artist: String? = nil) {
            self.title = title
            self.artist = artist
        }
    }

    public struct Fact: Hashable, Sendable, Identifiable {
        public var id: String
        public var text: String
        public var start: Double
        public var end: Double

        public init(id: String, text: String, start: Double, end: Double) {
            self.id = id
            self.text = text
            self.start = start
            self.end = end
        }
    }

    public struct Scene: Hashable, Sendable {
        public var start: Double
        public var end: Double
        public var appearances: [Appearance]
        /// Songs playing in the scene (Amazon live X-Ray only; empty for dataset titles).
        public var songs: [Song] = []
    }

    public var imdbID: String
    public var title: String
    public var year: Int?
    public var tmdbID: Int?
    public var asin: String?
    /// Seconds, from the end of the last scene.
    public var runtime: Double
    public var cast: [Person]
    public var scenes: [Scene]
    /// Amazon's spoken subtitle cues (start, end) in milliseconds, for syncing.
    public var cues: [XRaySync.Cue]
    /// Trivia facts with the time range they belong to (Amazon live X-Ray only; empty for dataset titles).
    public var trivia: [Fact] = []

    /// The scene playing at an Amazon time (seconds), if any.
    public func sceneIndex(at time: Double) -> Int? {
        var low = 0, high = scenes.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if scenes[mid].start <= time { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        guard let found, time < scenes[found].end else { return nil }
        return found
    }

    /// Who is in the scene at an Amazon time, in order of appearance. People who only show up later
    /// in the scene are left out until they appear, like Prime Video does.
    public func people(at time: Double) -> [Person] {
        guard let index = sceneIndex(at: time) else { return [] }
        return scenes[index].appearances
            .filter { $0.at <= time + 1 }
            .compactMap { cast.indices.contains($0.person) ? cast[$0.person] : nil }
            .filter { !$0.name.isEmpty }
    }

    /// Everyone in the scene at an Amazon time, whether or not they have appeared yet.
    public func sceneCast(at time: Double) -> [Person] {
        guard let index = sceneIndex(at: time) else { return [] }
        return scenes[index].appearances
            .compactMap { cast.indices.contains($0.person) ? cast[$0.person] : nil }
            .filter { !$0.name.isEmpty }
    }

    /// Songs playing in the scene at an Amazon time.
    public func songs(at time: Double) -> [Song] {
        guard let index = sceneIndex(at: time) else { return [] }
        return scenes[index].songs
    }

    /// Trivia facts for the moment at an Amazon time.
    public func facts(at time: Double) -> [Fact] {
        trivia.filter { $0.start <= time + 1 && time < $0.end }
    }

    /// Any music or trivia at all (so the UI can offer those sections only when there's something).
    public var hasExtras: Bool { !trivia.isEmpty || scenes.contains { !$0.songs.isEmpty } }
}

extension XRayTitle: Decodable {
    private enum CodingKeys: String, CodingKey { case imdb, title, year, tmdb, asin, runtime, cast, scenes, cues }

    private struct WirePerson: Decodable { let id: String; let name: String; let character: String? }

    /// `[start, end, [[person, at], ...]]` in milliseconds.
    private struct WireScene: Decodable {
        let start: Double, end: Double, appearances: [[Double]]
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            start = try c.decode(Double.self)
            end = try c.decode(Double.self)
            appearances = (try? c.decode([[Double]].self)) ?? []
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        imdbID = try c.decode(String.self, forKey: .imdb)
        title = try c.decode(String.self, forKey: .title)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        tmdbID = try c.decodeIfPresent(Int.self, forKey: .tmdb)
        asin = try c.decodeIfPresent(String.self, forKey: .asin)
        runtime = (try c.decode(Double.self, forKey: .runtime)) / 1000
        cast = try c.decode([WirePerson].self, forKey: .cast).map {
            Person(id: $0.id, name: $0.name, character: $0.character?.isEmpty == false ? $0.character : nil)
        }
        scenes = try c.decode([WireScene].self, forKey: .scenes).map { scene in
            Scene(start: scene.start / 1000, end: scene.end / 1000,
                  appearances: scene.appearances.compactMap { pair in
                      pair.count == 2 ? Appearance(person: Int(pair[0]), at: pair[1] / 1000) : nil
                  })
        }
        .sorted { $0.start < $1.start }
        cues = ((try c.decodeIfPresent([[Double]].self, forKey: .cues)) ?? []).compactMap { pair in
            pair.count == 2 ? XRaySync.Cue(start: pair[0], end: pair[1]) : nil
        }
    }
}

/// Fetches X-Ray files. They are static JSON on the `xray-data` branch of the Nextup repository,
/// one per movie, named by IMDb id, with an index of the ids that have one.
public actor XRayClient {
    public static let shared = XRayClient()
    public static let defaultBase = URL(string: "https://raw.githubusercontent.com/Alehaaaa/nextup/xray-data/v1/")!

    private let http: HTTPClient
    private let base: URL
    private var available: Set<String>?
    private var titles: [String: XRayTitle] = [:]

    public init(http: HTTPClient = .shared, base: URL = XRayClient.defaultBase) {
        self.http = http
        self.base = base
    }

    private var cacheDirectory: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("XRay", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The IMDb ids that have X-Ray. Cached on disk for a week.
    public func availableIDs() async -> Set<String> {
        if let available { return available }
        struct Index: Decodable { let movies: [String] }
        let file = cacheDirectory.appendingPathComponent("index.json")
        let fresh = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { Date().timeIntervalSince($0) < 7 * 86_400 } ?? false
        var data = fresh ? try? Data(contentsOf: file) : nil
        if data == nil, let fetched = await download(base.appendingPathComponent("index.json")) {
            data = fetched
            try? fetched.write(to: file, options: .atomic)
        }
        if data == nil { data = try? Data(contentsOf: file) }  // stale beats nothing
        let ids = Set((data.flatMap { try? JSONDecoder().decode(Index.self, from: $0) })?.movies ?? [])
        if !ids.isEmpty { available = ids }
        return ids
    }

    private func download(_ url: URL) async -> Data? {
        guard let result = try? await http.data("GET", url, timeout: 20), result.1.statusCode == 200 else { return nil }
        return result.0
    }

    /// The X-Ray for a movie, or nil when Amazon has none for it.
    public func title(imdbID: String) async -> XRayTitle? {
        if let cached = titles[imdbID] { return cached }
        guard await availableIDs().contains(imdbID) else { return nil }
        let file = cacheDirectory.appendingPathComponent("\(imdbID).json")
        var data = try? Data(contentsOf: file)
        if data == nil, let fetched = await download(base.appendingPathComponent("movie/\(imdbID).json")) {
            data = fetched
            try? fetched.write(to: file, options: .atomic)
        }
        guard let data, let title = try? JSONDecoder().decode(XRayTitle.self, from: data) else {
            Log.error("X-Ray file for \(imdbID) could not be read", "xray")
            return nil
        }
        titles[imdbID] = title
        return title
    }
}
