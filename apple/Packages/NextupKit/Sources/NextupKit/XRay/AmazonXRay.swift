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

    /// Best-effort X-Ray for a title, resolving its Amazon ASIN first when one isn't known.
    public func liveTitle(imdbID: String?, asin known: String?, title: String, year: Int?) async -> XRayTitle? {
        guard activeSession != nil else { return nil }
        var asin = known
        if asin == nil { asin = await resolveASIN(title: title, year: year) }
        guard let asin else { return nil }
        return await xray(asin: asin, imdbID: imdbID, title: title)
    }

    /// Finds an Amazon ASIN for a title by searching the signed-in account's Prime Video catalogue.
    /// Scraped from the search page, so best-effort; nil when nothing clearly matches.
    public func resolveASIN(title: String, year: Int?) async -> String? {
        guard let session = activeSession, !title.isEmpty else { return nil }
        let query: [String: String?] = ["k": title, "i": "instant-video"]
        guard let url = try? URL.build("https://www.amazon.com/s", query: query),
              let result = try? await http.data("GET", url, headers: [
                  "Cookie": session.cookie,
                  "Accept": "text/html",
                  "Accept-Language": "en-US,en;q=0.9",
              ], timeout: 20), result.1.statusCode == 200,
              let html = String(data: result.0, encoding: .utf8) else { return nil }
        // Each result row carries data-asin="B0..."; take the first that looks like a video ASIN.
        let pattern = #/data-asin="(B0[A-Z0-9]{8})"/#
        for match in html.matches(of: pattern) {
            return String(match.output.1)
        }
        return nil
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
    static func title(from root: [String: JSONValue], asin: String, imdbID: String?, fallbackTitle: String) -> XRayTitle? {
        guard let collections = widgetLists(root) else { return nil }

        // People widget: the one whose items are XrayPersonItem.
        var cast: [XRayTitle.Person] = []
        var index: [String: Int] = [:]
        if let people = collections.first(where: { list in
            list["items"]?.array?.contains { $0.object?["item"]?.object?["blueprint"]?.object?["id"]?.stringValue == "XrayPersonItem" } ?? false
        }), case .array(let items)? = people["items"] {
            for entry in items {
                guard let item = entry.object, let id = item["id"]?.stringValue, id.hasPrefix("/name"),
                      let text = item["item"]?.object?["textMap"]?.object else { continue }
                let nameID = id.split(separator: "/").dropFirst().first.map(String.init) ?? id
                guard index[nameID] == nil else { continue }
                index[nameID] = cast.count
                cast.append(XRayTitle.Person(id: nameID, name: text["PRIMARY"]?.stringValue ?? "",
                                             character: text["SECONDARY"]?.stringValue))
            }
        }

        // Scenes with the people who appear, from the people widget's partitioned change list.
        var scenes: [XRayTitle.Scene] = []
        if let people = collections.first(where: { $0["partitionedChangeList"]?.array?.first?.object?["changesCollection"] != nil }),
           case .array(let changes)? = people["partitionedChangeList"] {
            for change in changes {
                guard let scene = change.object, let range = scene["timeRange"]?.object,
                      let start = range["startTime"]?.double, let end = range["endTime"]?.double else { continue }
                var appearances: [XRayTitle.Appearance] = []
                for member in scene["changesCollection"]?.array ?? [] {
                    guard let itemID = member.object?["itemId"]?.stringValue, itemID.contains("/name") else { continue }
                    let nameID = itemID.split(separator: "/").last.map(String.init) ?? itemID
                    guard let position = index[nameID] else { continue }
                    let at = member.object?["timeRange"]?.object?["startTime"]?.double ?? start
                    if !appearances.contains(where: { $0.person == position }) {
                        appearances.append(XRayTitle.Appearance(person: position, at: at / 1000))
                    }
                }
                scenes.append(XRayTitle.Scene(start: start / 1000, end: end / 1000,
                                              appearances: appearances.sorted { $0.at < $1.at }))
            }
        }
        scenes.sort { $0.start < $1.start }
        guard !scenes.isEmpty else { return nil }

        let name = title(in: root) ?? fallbackTitle
        return XRayTitle(imdbID: imdbID ?? "", title: name, year: nil, tmdbID: nil, asin: asin,
                         runtime: scenes.last?.end ?? 0, cast: cast, scenes: scenes, cues: [])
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
