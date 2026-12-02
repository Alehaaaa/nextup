import Foundation

/// Live X-Ray straight from the viewer's own Amazon account, for titles the published dataset misses
/// (TV episodes, newer movies). It needs the viewer to sign in to Amazon once; nothing here works
/// without that, and no credentials are shared with anyone. BETA: the X-Ray endpoints are Amazon's own
/// and undocumented, so this can break when Amazon changes them.
///
/// The session is the cookies from an in-app Amazon sign-in (see `AmazonSignIn` in the app), kept in
/// the Keychain. With them, `xray(asin:)` asks Amazon for the same X-Ray page the web player shows and
/// turns it into an `XRayTitle`.
public struct AmazonSession: Codable, Sendable, Hashable {
    /// The `Cookie:` header captured from the signed-in web session.
    public var cookie: String
    /// A stable per-install device id Amazon ties the requests to.
    public var deviceID: String
    /// Amazon marketplace (US by default — the dataset and X-Ray coverage are US).
    public var marketplaceID: String

    public init(cookie: String, deviceID: String = UUID().uuidString, marketplaceID: String = "ATVPDKIKX0DER") {
        self.cookie = cookie
        self.deviceID = deviceID
        self.marketplaceID = marketplaceID
    }
}

public actor AmazonXRayClient {
    public static let shared = AmazonXRayClient()

    /// A web-player device type; the X-Ray widgets come back in the `XRAY_WEB_2020_V1` scheme.
    static let deviceTypeID = "AOAGZA014O5RE"
    static let host = "https://atv-ps.amazon.com"

    private let http: HTTPClient
    private let secrets: SecretStoring?
    private var cache: [String: XRayTitle] = [:]

    public init(http: HTTPClient = .shared, secrets: SecretStoring? = nil) {
        self.http = http
        self.secrets = secrets
    }

    // MARK: Session

    public nonisolated func session(_ secrets: SecretStoring) -> AmazonSession? {
        guard let raw = secrets.string(for: SecretKey.amazonSession), let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AmazonSession.self, from: data)
    }

    public nonisolated func isSignedIn(_ secrets: SecretStoring) -> Bool {
        session(secrets)?.cookie.isEmpty == false
    }

    public nonisolated func signIn(cookie: String, into secrets: SecretStoring) {
        let existing = session(secrets)
        let session = AmazonSession(cookie: cookie, deviceID: existing?.deviceID ?? UUID().uuidString,
                                    marketplaceID: existing?.marketplaceID ?? "ATVPDKIKX0DER")
        if let data = try? JSONEncoder().encode(session) {
            secrets.set(String(decoding: data, as: UTF8.self), for: SecretKey.amazonSession)
        }
    }

    public nonisolated func signOut(_ secrets: SecretStoring) {
        secrets.set(nil, for: SecretKey.amazonSession)
    }

    // MARK: Fetch

    private var activeSession: AmazonSession? { secrets.flatMap(session) }

    /// Live X-Ray for an Amazon title (ASIN), or nil when the account has none or is signed out.
    public func xray(asin: String, imdbID: String? = nil, title fallbackTitle: String = "") async -> XRayTitle? {
        if let cached = cache[asin] { return cached }
        guard let session = activeSession else { return nil }
        guard let page = await fetchXRayPage(asin: asin, session: session) else {
            Log.error("Amazon X-Ray page for \(asin) could not be fetched", "xray")
            return nil
        }
        guard let title = AmazonXRayParser.title(from: page, asin: asin, imdbID: imdbID, fallbackTitle: fallbackTitle) else {
            Log.error("Amazon X-Ray page for \(asin) had no scenes", "xray")
            return nil
        }
        cache[asin] = title
        return title
    }

    /// Best-effort X-Ray for a movie, resolving its Amazon ASIN first when one isn't known.
    public func liveTitle(imdbID: String?, asin known: String?, title: String, year: Int?) async -> XRayTitle? {
        guard activeSession != nil else { return nil }
        var asin = known
        if asin == nil { asin = await resolveASIN(title: title, year: year) }
        guard let asin else { Log.error("Amazon X-Ray: no ASIN for \(title)", "xray"); return nil }
        return await xray(asin: asin, imdbID: imdbID, title: title)
    }

    /// Best-effort X-Ray for one episode: finds the show, then that episode's Amazon id, then its X-Ray.
    public func liveEpisode(imdbID: String?, show: String, season: Int, episode: Int) async -> XRayTitle? {
        guard activeSession != nil else { Log.info("Amazon X-Ray: signed out, skipping \(show)", "xray"); return nil }
        Log.info("Amazon X-Ray: looking up \(show) S\(season)E\(episode)", "xray")
        guard let series = await resolveASIN(title: show, year: nil) else {
            Log.error("Amazon X-Ray: no series match for \(show)", "xray"); return nil
        }
        Log.info("Amazon X-Ray: series \(show) -> \(series), finding episode", "xray")
        guard let episodeASIN = await episodeASIN(series: series, season: season, episode: episode) else {
            Log.error("Amazon X-Ray: no episode id for \(show) S\(season)E\(episode) (series \(series))", "xray"); return nil
        }
        Log.info("Amazon X-Ray: \(show) S\(season)E\(episode) -> \(episodeASIN), fetching X-Ray", "xray")
        return await xray(asin: episodeASIN, imdbID: imdbID, title: show)
    }

    /// Finds an Amazon ASIN for a title by searching the signed-in account's Prime Video catalogue.
    /// Scraped from the search page, so best-effort; nil when nothing clearly matches.
    public func resolveASIN(title: String, year: Int?) async -> String? {
        guard !title.isEmpty else { return nil }
        guard let html = await fetchHTML("https://www.amazon.com/s", query: ["k": title, "i": "instant-video"]) else {
            Log.error("Amazon X-Ray: search for \(title) could not be fetched", "xray"); return nil
        }
        // A result links to /gp/video/detail/<ASIN>; fall back to the first data-asin.
        if let m = html.firstMatch(of: #/\/gp\/video\/detail\/(B0[A-Z0-9]{8})/#) { return String(m.output.1) }
        if let m = html.firstMatch(of: #/data-asin="(B0[A-Z0-9]{8})"/#) { return String(m.output.1) }
        Log.error("Amazon X-Ray: search for \(title) matched no ASIN", "xray")
        return nil
    }

    /// The Amazon id of one episode, read from the series' detail page. The page's JSON tags each
    /// title with `titleID`, `titleType`, `seasonNumber` and `episodeNumber`; we take the episode
    /// whose numbers match. Best-effort — nil when the season isn't the one the page loaded.
    public func episodeASIN(series: String, season: Int, episode: Int) async -> String? {
        guard let html = await fetchHTML("https://www.amazon.com/gp/video/detail/\(series)", query: [:]) else { return nil }
        for m in html.matches(of: #/"titleID":"(B0[A-Z0-9]{8})"/#) {
            let asin = String(m.output.1)
            // Look at the JSON around this id for its episode and season numbers.
            let range = m.range
            let lower = html.index(range.lowerBound, offsetBy: -600, limitedBy: html.startIndex) ?? html.startIndex
            let upper = html.index(range.upperBound, offsetBy: 600, limitedBy: html.endIndex) ?? html.endIndex
            let window = String(html[lower..<upper])
            guard number(of: "episodeNumber", in: window) == episode else { continue }
            if let se = number(of: "seasonNumber", in: window), se != season { continue }
            return asin  // first match in document order
        }
        return nil
    }

    private func number(of key: String, in text: String) -> Int? {
        guard let m = try? Regex("\"\(key)\":([0-9]+)").firstMatch(in: text) else { return nil }
        return Int(text[m.range].split(separator: ":").last.map(String.init) ?? "")
    }

    private func fetchHTML(_ base: String, query: [String: String?]) async -> String? {
        guard let session = activeSession, let url = try? URL.build(base, query: query),
              let result = try? await http.data("GET", url, headers: [
                  "Cookie": session.cookie,
                  "Accept": "text/html,application/xhtml+xml",
                  "Accept-Language": "en-US,en;q=0.9",
              ], timeout: 20), result.1.statusCode == 200 else { return nil }
        return String(data: result.0, encoding: .utf8)
    }

    private func fetchXRayPage(asin: String, session: AmazonSession) async -> [String: JSONValue]? {
        let serviceToken = jsonString([
            "consumptionType": "Streaming", "deviceClass": "normal",
            "playbackMode": "playback", "vcid": asin,
        ])
        let query: [String: String?] = [
            "deviceID": session.deviceID, "deviceTypeID": Self.deviceTypeID, "firmware": "1",
            "format": "json", "version": "1", "marketplaceID": session.marketplaceID, "uxLocale": "en_US",
            "pageId": "fullScreen", "pageType": "xray", "swiftPriority": "nonCritical",
            "featureScheme": "XRAY_WEB_2020_V1", "decorationScheme": "none",
            "serviceToken": serviceToken, "userWatchSessionId": UUID().uuidString,
        ]
        guard let url = try? URL.build("\(Self.host)/swift/page/xrayVOD", query: query) else { return nil }
        guard let result = try? await http.data("GET", url, headers: [
            "Cookie": session.cookie,
            "Accept": "application/json",
            "Origin": "https://www.amazon.com",
            "Referer": "https://www.amazon.com/",
        ], timeout: 25), result.1.statusCode == 200 else { return nil }
        guard case .object(let root)? = try? JSONDecoder().decode(JSONValue.self, from: result.0) else { return nil }
        return root
    }

    private func jsonString(_ dict: [String: String]) -> String {
        (try? String(decoding: JSONSerialization.data(withJSONObject: dict), as: UTF8.self)) ?? "{}"
    }
}

/// Turns Amazon's xrayVOD JSON into an `XRayTitle`. The widget layout mirrors what the research
/// scraper (xray-collector) reads: scene change-lists and a people widget with per-scene appearances.
enum AmazonXRayParser {
    /// What an X-Ray item is, looked up by its item id.
    private enum Item {
        case person(Int)                 // index into cast
        case song(XRayTitle.Song)
        case fact(String)                // trivia text
    }

    static func title(from root: [String: JSONValue], asin: String, imdbID: String?, fallbackTitle: String) -> XRayTitle? {
        guard let collections = widgetLists(root) else { return nil }

        // Catalogue every item across the widgets, so people, music and trivia can be told apart by id.
        var cast: [XRayTitle.Person] = []
        var catalog: [String: Item] = [:]
        for list in collections {
            for entry in list["items"]?.array ?? [] {
                guard let item = entry.object, let id = item["id"]?.stringValue,
                      let inner = item["item"]?.object else { continue }
                let blueprint = inner["blueprint"]?.object?["id"]?.stringValue ?? ""
                let text = inner["textMap"]?.object
                let primary = text?["PRIMARY"]?.stringValue
                let secondary = text?["SECONDARY"]?.stringValue
                if catalog[id] != nil { continue }
                if id.hasPrefix("/name") || blueprint == "XrayPersonItem" {
                    guard let primary else { continue }
                    catalog[id] = .person(cast.count)
                    cast.append(XRayTitle.Person(id: id.split(separator: "/").dropFirst().first.map(String.init) ?? id,
                                                 name: primary, character: secondary))
                } else if id.contains("/music") || blueprint.contains("Music") || blueprint.contains("Song") {
                    guard let primary, !primary.isEmpty else { continue }
                    catalog[id] = .song(XRayTitle.Song(title: primary, artist: secondary))
                } else if id.contains("/fact") || id.contains("/trivia") || blueprint.contains("Fact") || blueprint.contains("Trivia") {
                    let fact = [primary, secondary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
                    if !fact.isEmpty { catalog[id] = .fact(fact) }
                }
            }
        }

        // Walk the scene change-lists; a change's items may be people, songs or trivia.
        var scenes: [XRayTitle.Scene] = []
        var trivia: [XRayTitle.Fact] = []
        var seenFact = Set<String>()
        for list in collections {
            guard let changes = list["partitionedChangeList"]?.array,
                  changes.first?.object?["changesCollection"] != nil else { continue }
            for change in changes {
                guard let scene = change.object, let range = scene["timeRange"]?.object,
                      let start = range["startTime"]?.double, let end = range["endTime"]?.double else { continue }
                var appearances: [XRayTitle.Appearance] = []
                var songs: [XRayTitle.Song] = []
                for member in scene["changesCollection"]?.array ?? [] {
                    guard let itemID = member.object?["itemId"]?.stringValue, let item = catalog[itemID] else { continue }
                    let at = member.object?["timeRange"]?.object?["startTime"]?.double ?? start
                    switch item {
                    case .person(let position):
                        if !appearances.contains(where: { $0.person == position }) {
                            appearances.append(XRayTitle.Appearance(person: position, at: at / 1000))
                        }
                    case .song(let song):
                        if !songs.contains(song) { songs.append(song) }
                    case .fact(let text):
                        if seenFact.insert(itemID).inserted {
                            trivia.append(XRayTitle.Fact(id: itemID, text: text, start: start / 1000, end: end / 1000))
                        }
                    }
                }
                mergeScene(&scenes, start: start / 1000, end: end / 1000,
                           appearances: appearances.sorted { $0.at < $1.at }, songs: songs)
            }
        }
        scenes.sort { $0.start < $1.start }
        guard !scenes.isEmpty else { return nil }

        let name = title(in: root) ?? fallbackTitle
        return XRayTitle(imdbID: imdbID ?? "", title: name, year: nil, tmdbID: nil, asin: asin,
                         runtime: scenes.last?.end ?? 0, cast: cast, scenes: scenes, cues: [],
                         trivia: trivia.sorted { $0.start < $1.start })
    }

    /// People and music can arrive in separate change-lists keyed to the same scene times; merge them.
    private static func mergeScene(_ scenes: inout [XRayTitle.Scene], start: Double, end: Double,
                                   appearances: [XRayTitle.Appearance], songs: [XRayTitle.Song]) {
        if let i = scenes.firstIndex(where: { abs($0.start - start) < 0.5 && abs($0.end - end) < 0.5 }) {
            for a in appearances where !scenes[i].appearances.contains(where: { $0.person == a.person }) {
                scenes[i].appearances.append(a)
            }
            scenes[i].appearances.sort { $0.at < $1.at }
            for s in songs where !scenes[i].songs.contains(s) { scenes[i].songs.append(s) }
        } else {
            scenes.append(XRayTitle.Scene(start: start, end: end, appearances: appearances, songs: songs))
        }
    }

    /// The widget lists under the X-Ray page's centre section, flattened.
    private static func widgetLists(_ root: [String: JSONValue]) -> [[String: JSONValue]]? {
        var found: [[String: JSONValue]] = []
        func walk(_ value: JSONValue) {
            switch value {
            case .object(let object):
                if object["items"] != nil || object["partitionedChangeList"] != nil { found.append(object) }
                for child in object.values { walk(child) }
            case .array(let array):
                for child in array { walk(child) }
            default: break
            }
        }
        guard case .object(let page)? = root["page"] else { return nil }
        walk(.object(page))
        return found.isEmpty ? nil : found
    }

    private static func title(in root: [String: JSONValue]) -> String? {
        root["page"]?.object?["pageTitle"]?.stringValue
    }
}

extension JSONValue {
    public var objectValue: [String: JSONValue]? { if case .object(let v) = self { return v } else { return nil } }
    public var arrayValue: [JSONValue]? { if case .array(let v) = self { return v } else { return nil } }
    public var double: Double? {
        switch self {
        case .number(let v): return v
        case .string(let v): return Double(v)
        default: return nil
        }
    }
    var object: [String: JSONValue]? { objectValue }
    var array: [JSONValue]? { arrayValue }
}
