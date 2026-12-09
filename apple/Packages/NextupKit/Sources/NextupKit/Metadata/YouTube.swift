import Foundation

/// A playable YouTube (or IMDb) video.
public struct VideoStream: Hashable, Sendable {
    public var url: URL
    /// Pixel height when known.
    public var height: Int?
    /// A Cobalt tunnel: streams fine in mpv but has no byte ranges, so Apple's player can't open it.
    public var isRelay: Bool

    public init(url: URL, height: Int? = nil, isRelay: Bool = false) {
        self.url = url
        self.height = height
        self.isRelay = isRelay
    }
}

/// A video found by YouTube search.
public struct YouTubeVideo: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var channel: String?
    public var duration: String?
    public var views: String?
    public var published: String?
    public var thumbnail: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg") }
    public var watchURL: URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }
}

/// YouTube on the device, through the same InnerTube API the apps use: search, and turning a video
/// id into something Apple's player can open. The iOS client hands back an HLS manifest (adaptive,
/// up to 1080p, audio included); the Android VR client gives progressive MP4s without signature
/// work; Cobalt is the last resort.
public actor YouTubeClient {
    public static let shared = YouTubeClient()

    private let http: HTTPClient
    private let cobalt: CobaltClient
    private var cache: [String: (stream: VideoStream, at: Date)] = [:]
    /// YouTube's anonymous visitor id. Player requests without one are more often asked to sign in.
    private var visitorData: String?
    private var visitorTried: Date?
    /// The client that last gave working streams, per kind of request, tried first next time.
    private var preferredClient: [StreamNeed: String] = [:]

    public init(http: HTTPClient = .shared, cobalt: CobaltClient = CobaltClient()) {
        self.http = http
        self.cobalt = cobalt
    }

    struct Client {
        let name: String
        let id: String
        let version: String
        let userAgent: String
        let extra: [String: Any]
    }

    static let iOS = Client(name: "IOS", id: "5", version: "20.10.4",
                            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
                            extra: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"])
    static let androidVR = Client(name: "ANDROID_VR", id: "28", version: "1.62.27",
                                  userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
                                  extra: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": 32])
    /// The Apple Vision Pro app: served without a PO token and with plain (unsigned) URLs, H.264 to
    /// 1080p plus AAC, but no single muxed file. The Flutter app's first rung since 2026-11.
    static let visionOS = Client(name: "VISIONOS", id: "101", version: "1.02",
                                 userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
                                 extra: ["deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS",
                                         "osVersion": "26.5.23O471", "timeZone": "UTC", "utcOffsetMinutes": 0])
    /// The Android app without `androidSdkVersion`, which keeps YouTube's PO-token gate shut; still
    /// serves the 360p muxed MP4 (itag 18).
    static let androidSdkless = Client(name: "ANDROID", id: "3", version: "20.10.38",
                                       userAgent: "com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip",
                                       extra: ["osName": "Android", "osVersion": "11"])
    static let tv = Client(name: "TVHTML5", id: "7", version: "7.20250923.13.00",
                           userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version",
                           extra: [:])
    static let web = Client(name: "WEB", id: "1", version: "2.20250101.00.00",
                            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                            extra: [:])

    private func innertube(_ endpoint: String, client: Client, body: [String: Any], timeout: TimeInterval = 12) async throws -> [String: Any] {
        var context = ["clientName": client.name, "clientVersion": client.version, "hl": "en", "gl": "US"] as [String: Any]
        context.merge(client.extra) { $1 }
        if let visitorData { context["visitorData"] = visitorData }
        var payload = body
        payload["context"] = ["client": context]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let url = try URL.build("https://www.youtube.com/youtubei/v1/\(endpoint)", query: ["prettyPrint": "false"])
        var headers = [
            "User-Agent": client.userAgent,
            "X-YouTube-Client-Name": client.id,
            "X-YouTube-Client-Version": client.version,
            "Origin": "https://www.youtube.com",
        ]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        let (response, status) = try await http.data("POST", url, headers: headers, body: .json(data), timeout: timeout)
        guard (200..<300).contains(status.statusCode) else { throw HTTPError.status(status.statusCode, "") }
        let json = (try JSONSerialization.jsonObject(with: response)) as? [String: Any] ?? [:]
        if visitorData == nil, let fresh = (json["responseContext"] as? [String: Any])?["visitorData"] as? String, !fresh.isEmpty {
            visitorData = fresh
        }
        return json
    }

    // MARK: Playing

    /// A stream Apple's player can open (`allowRelay` adds Cobalt tunnels, which only mpv can play).
    public func resolve(videoID: String, maxHeight: Int = 1080, allowRelay: Bool = false) async -> VideoStream? {
        guard CobaltClient.isValidVideoID(videoID) else { return nil }
        if let hit = cache[videoID], Date().timeIntervalSince(hit.at) < 3 * 3600, allowRelay || !hit.stream.isRelay { return hit.stream }
        let body: [String: Any] = ["videoId": videoID, "contentCheckOk": true, "racyCheckOk": true]

        if visitorData == nil {
            // Any answer carries a visitor id; the lightest is the visitor_id endpoint itself.
            _ = try? await innertube("visitor_id", client: Self.web, body: [:])
        }

        var found: VideoStream?
        var reasons: [String] = []
        for client in [Self.androidVR, Self.iOS, Self.tv] where found == nil {
            do {
                let player = try await innertube("player", client: client, body: body)
                guard Self.playable(player) else {
                    reasons.append("\(client.name): \(Self.reason(player))")
                    continue
                }
                let streaming = player["streamingData"] as? [String: Any]
                if let hls = (streaming?["hlsManifestUrl"] as? String).flatMap(URL.init(string:)) {
                    found = VideoStream(url: hls, height: maxHeight)
                } else if let progressive = Self.bestProgressive(player, maxHeight: maxHeight) {
                    found = progressive
                } else {
                    reasons.append("\(client.name): no direct formats")
                }
            } catch {
                reasons.append("\(client.name): \(Log.describe(error))")
            }
        }
        if found == nil, allowRelay, let url = await cobalt.resolve(videoID: videoID, maxHeight: maxHeight) {
            found = VideoStream(url: url, height: maxHeight, isRelay: true)
        }
        if let found { cache[videoID] = (found, Date()) } else {
            Log.error("YouTube \(videoID): no playable stream (\(reasons.joined(separator: "; ")))", "youtube")
        }
        return found
    }

    static func reason(_ player: [String: Any]) -> String {
        let status = player["playabilityStatus"] as? [String: Any]
        return [status?["status"] as? String, status?["reason"] as? String].compactMap { $0 }.joined(separator: " ")
    }

    static func playable(_ player: [String: Any]) -> Bool {
        ((player["playabilityStatus"] as? [String: Any])?["status"] as? String) == "OK"
    }

    /// The tallest muxed MP4 (audio included) at or under `maxHeight`.
    static func bestProgressive(_ player: [String: Any], maxHeight: Int) -> VideoStream? {
        let formats = ((player["streamingData"] as? [String: Any])?["formats"] as? [[String: Any]]) ?? []
        let usable = formats.compactMap { format -> VideoStream? in
            guard let raw = format["url"] as? String, let url = URL(string: raw),
                  (format["mimeType"] as? String)?.hasPrefix("video/mp4") == true else { return nil }
            return VideoStream(url: url, height: format["height"] as? Int)
        }
        let fitting = usable.filter { ($0.height ?? 0) <= maxHeight }
        return (fitting.isEmpty ? usable : fitting).max { ($0.height ?? 0) < ($1.height ?? 0) }
    }

    // MARK: Streams for the app's players

    /// What a caller can play: one URL with sound (Apple's player, for Clips), or video and audio
    /// side by side (mpv, for trailers and YouTube videos).
    public enum StreamNeed: Hashable, Sendable { case single, pair }

    public struct Streams: Hashable, Sendable {
        /// Best video at or under the cap; silent when `audio` is set.
        public var video: URL
        public var audio: URL?
        /// One URL with picture and sound: an HLS manifest or a muxed MP4.
        public var single: URL?
        public var height: Int?
        /// The InnerTube client that served them, for the log.
        public var client: String
    }

    /// The Flutter app's client ladder, done natively: one `player` request per client (no watch
    /// page, no player script, no signature solving), the last client that worked tried first, and a
    /// rung only accepted once the URLs it picked actually answer (YouTube often hands out URLs that
    /// 403). Usually one round trip plus a probe, so a clip is ready in about a second.
    public func streams(videoID: String, maxHeight: Int = 1080, need: StreamNeed) async -> Streams? {
        guard CobaltClient.isValidVideoID(videoID) else { return nil }
        if visitorData == nil, (visitorTried.map { Date().timeIntervalSince($0) > 600 } ?? true) {
            visitorTried = Date()
            _ = try? await innertube("visitor_id", client: Self.web, body: [:], timeout: 4)
        }
        var ladder = [Self.visionOS, Self.iOS, Self.androidVR, Self.androidSdkless]
        if let preferred = preferredClient[need], let index = ladder.firstIndex(where: { $0.name == preferred }), index > 0 {
            ladder.insert(ladder.remove(at: index), at: 0)
        }
        let body: [String: Any] = ["videoId": videoID, "contentCheckOk": true, "racyCheckOk": true]
        var reasons: [String] = []
        for client in ladder {
            let player: [String: Any]
            do {
                player = try await innertube("player", client: client, body: body, timeout: 6)
            } catch {
                reasons.append("\(client.name): \(Log.describe(error))")
                continue
            }
            guard Self.playable(player) else {
                reasons.append("\(client.name): \(Self.reason(player))")
                continue
            }
            let found = Self.pick(player, maxHeight: maxHeight, client: client.name)
            switch need {
            case .single:
                guard let single = found.single else { reasons.append("\(client.name): no single file"); continue }
                guard await answers(single.url, hls: single.hls) else { reasons.append("\(client.name): single file refused"); continue }
                preferredClient[need] = client.name
                return Streams(video: single.url, audio: nil, single: single.url, height: single.height, client: client.name)
            case .pair:
                if let video = found.video {
                    let audioOK: Bool
                    if let audio = found.audio { audioOK = await answers(audio, hls: false) } else { audioOK = true }
                    if audioOK, await answers(video.url, hls: false) {
                        preferredClient[need] = client.name
                        return Streams(video: video.url, audio: found.audio, single: found.single?.url,
                                       height: video.height, client: client.name)
                    }
                    reasons.append("\(client.name): streams refused")
                }
                if let single = found.single, await answers(single.url, hls: single.hls) {
                    preferredClient[need] = client.name
                    return Streams(video: single.url, audio: nil, single: single.url, height: single.height, client: client.name)
                }
                if found.video == nil { reasons.append("\(client.name): no direct formats") }
            }
        }
        Log.info("YouTube \(videoID): no direct streams (\(reasons.joined(separator: "; ")))", "youtube")
        return nil
    }

    struct Picked {
        var video: (url: URL, height: Int?)?
        var audio: URL?
        var single: (url: URL, height: Int?, hls: Bool)?
    }

    /// The best plain-URL streams in a player answer. Formats behind a signature cipher are skipped:
    /// solving those needs YouTube's player script, which is what makes the slow path slow.
    static func pick(_ player: [String: Any], maxHeight: Int, client: String) -> Picked {
        let streaming = player["streamingData"] as? [String: Any]
        var picked = Picked()
        let adaptive = (streaming?["adaptiveFormats"] as? [[String: Any]]) ?? []
        func url(_ format: [String: Any]) -> URL? { (format["url"] as? String).flatMap(URL.init(string:)) }
        func mime(_ format: [String: Any]) -> String { (format["mimeType"] as? String) ?? "" }

        // Video: H.264 MP4 first (hardware decoding everywhere), then any MP4, then WebM; tallest under the cap.
        let videos = adaptive.filter { mime($0).hasPrefix("video/") && url($0) != nil && (($0["height"] as? Int) ?? 0) <= maxHeight }
        func tallest(_ list: [[String: Any]]) -> [String: Any]? {
            list.max { (($0["height"] as? Int) ?? 0, ($0["bitrate"] as? Int) ?? 0) < (($1["height"] as? Int) ?? 0, ($1["bitrate"] as? Int) ?? 0) }
        }
        let bestH264 = tallest(videos.filter { mime($0).contains("avc1") })
        let bestMP4 = tallest(videos.filter { mime($0).hasPrefix("video/mp4") })
        let bestAny = tallest(videos)
        // Take H.264 unless another codec is taller.
        var video = bestH264
        for other in [bestMP4, bestAny] {
            if let other, ((other["height"] as? Int) ?? 0) > ((video?["height"] as? Int) ?? 0) { video = other }
        }
        if let video, let link = url(video) { picked.video = (link, video["height"] as? Int) }

        let audios = adaptive.filter { mime($0).hasPrefix("audio/") && url($0) != nil }
        let bestAudio = (audios.filter { mime($0).hasPrefix("audio/mp4") }.isEmpty ? audios : audios.filter { mime($0).hasPrefix("audio/mp4") })
            .max { (($0["bitrate"] as? Int) ?? 0) < (($1["bitrate"] as? Int) ?? 0) }
        if let bestAudio, let link = url(bestAudio) { picked.audio = link }
        if picked.video != nil, picked.audio == nil { picked.video = nil } // silent video alone is no use

        if let hls = (streaming?["hlsManifestUrl"] as? String).flatMap(URL.init(string:)) {
            picked.single = (hls, nil, true)
        } else if let progressive = bestProgressive(player, maxHeight: maxHeight) {
            picked.single = (progressive.url, progressive.height, false)
        }
        return picked
    }

    /// Whether a stream URL really opens: two bytes for a file, the playlist for HLS.
    private func answers(_ url: URL, hls: Bool) async -> Bool {
        let headers = hls ? [:] : ["Range": "bytes=0-1"]
        guard let result = try? await http.data("GET", url, headers: headers, timeout: 5),
              (200..<300).contains(result.1.statusCode) else { return false }
        return !hls || String(decoding: result.0.prefix(16), as: UTF8.self).hasPrefix("#EXTM3U")
    }

    // MARK: Search

    public func search(_ query: String) async throws -> [YouTubeVideo] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        // "EgIQAQ==" limits results to videos.
        let json = try await innertube("search", client: Self.web, body: ["query": trimmed, "params": "EgIQAQ=="])
        return Self.videos(in: json)
    }

    /// Every videoRenderer anywhere in a search answer, in order.
    static func videos(in json: Any) -> [YouTubeVideo] {
        var found: [YouTubeVideo] = []
        var seen = Set<String>()
        func text(_ value: Any?) -> String? {
            guard let object = value as? [String: Any] else { return nil }
            if let simple = object["simpleText"] as? String { return simple }
            let runs = (object["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
            return runs?.isEmpty == false ? runs : nil
        }
        func walk(_ node: Any) {
            if let object = node as? [String: Any] {
                if let renderer = object["videoRenderer"] as? [String: Any], let id = renderer["videoId"] as? String,
                   let title = text(renderer["title"]), seen.insert(id).inserted {
                    found.append(YouTubeVideo(id: id, title: title, channel: text(renderer["ownerText"]) ?? text(renderer["longBylineText"]),
                                              duration: text(renderer["lengthText"]), views: text(renderer["shortViewCountText"]) ?? text(renderer["viewCountText"]),
                                              published: text(renderer["publishedTimeText"])))
                    return
                }
                for value in object.values { walk(value) }
            } else if let array = node as? [Any] {
                for value in array { walk(value) }
            }
        }
        walk(json)
        return found
    }
}

/// IMDb's own trailer files (direct MP4s, no YouTube involved), the Flutter app's backup source.
public enum IMDbTrailer {
    public static func resolve(imdbID: String, maxHeight: Int = 1080, http: HTTPClient = .shared) async -> VideoStream? {
        let query = "query Trailer($id: ID!) { title(id: $id) { primaryVideos(first: 1) { edges { node { playbackURLs { url displayName { value } videoMimeType } } } } } }"
        guard let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": ["id": imdbID]]),
              let url = URL(string: "https://graphql.imdb.com/"),
              let result = try? await http.data("POST", url, headers: ["Referer": "https://www.imdb.com/", "User-Agent": "Mozilla/5.0"], body: .json(body), timeout: 8),
              result.1.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any] else { return nil }
        return pick(json, maxHeight: maxHeight)
    }

    static func pick(_ json: [String: Any], maxHeight: Int) -> VideoStream? {
        let title = (json["data"] as? [String: Any])?["title"] as? [String: Any]
        let edges = ((title?["primaryVideos"] as? [String: Any])?["edges"] as? [[String: Any]]) ?? []
        let urls = ((edges.first?["node"] as? [String: Any])?["playbackURLs"] as? [[String: Any]]) ?? []
        let candidates = urls.compactMap { entry -> VideoStream? in
            guard (entry["videoMimeType"] as? String) == "MP4", let raw = entry["url"] as? String, let url = URL(string: raw) else { return nil }
            let label = ((entry["displayName"] as? [String: Any])?["value"] as? String) ?? ""
            let height = Int(label.prefix { $0.isNumber }) ?? 360
            return VideoStream(url: url, height: height)
        }
        let fitting = candidates.filter { ($0.height ?? 0) <= maxHeight }
        return (fitting.isEmpty ? candidates : fitting).max { ($0.height ?? 0) < ($1.height ?? 0) }
    }
}
