import AVFoundation
import NextupKit
import YouTubeKit

/// YouTube playback, resolved the way the original Nextup app does it:
///
/// 1. Direct: `YouTubeClient.streams`, the Flutter app's InnerTube client ladder (visionOS first,
///    then iOS, Android VR and Android). One request per client, no player script, URLs probed
///    before they are used, the last working client tried first. Usually about a second.
/// 2. Cobalt: a public relay, for when YouTube bot-checks this device. Clips only take its direct
///    googlevideo links (Apple's player needs byte ranges); mpv also takes its tunnels.
/// 3. YouTubeKit (github.com/alexeichhorn/YouTubeKit): runs YouTube's player script locally and
///    falls back to its remote yt-dlp worker. Works on almost anything but takes 5 to 15 seconds,
///    so it is only the last resort.
///
/// Trailers and YouTube videos play in mpv with the HD video stream and the audio side by side;
/// Clips play one file with sound (HLS or muxed MP4) in Apple's player, which pages smoothly.
/// As in the Flutter app, at most two lookups run at once and the clip on screen jumps the queue
/// ahead of the ones being fetched for later. Results are shared while running and kept until
/// their links expire.
@MainActor
enum YouTubePlayback {
    enum Purpose: String {
        /// mpv: best video with separate audio.
        case player
        /// Apple's player in Clips: one URL with sound.
        case clip
    }

    struct Source {
        /// Best video up to 1080p (silent when `audio` is set), or the single file.
        var video: URL
        var audio: URL?
        /// Sound and picture in one URL, for Apple's player.
        var muxed: URL?
        var height: Int?
    }

    private static var cache: [String: (source: Source, until: Date)] = [:]
    private static var running: [String: Task<Source?, Never>] = [:]
    private static let slots = LookupSlots(limit: 2)

    /// Starts the lookup now so a later `source` returns at once.
    static func prefetch(_ videoID: String, purpose: Purpose = .player) {
        Task { _ = await source(videoID: videoID, purpose: purpose, foreground: false) }
    }

    /// Moves a queued lookup ahead of the others (the clip that just came on screen).
    static func promote(_ videoID: String, purpose: Purpose = .clip) {
        slots.promote(key(videoID, purpose))
    }

    /// The streams for a video, or nil when nothing playable was found.
    static func source(videoID: String, maxHeight: Int = 1080, purpose: Purpose = .player,
                       foreground: Bool = true) async -> Source? {
        let key = key(videoID, purpose)
        if let hit = cache[key] {
            if hit.until > Date() { return hit.source }
            cache[key] = nil
        }
        if let task = running[key] {
            if foreground { slots.promote(key) }
            return await task.value
        }
        // Unstructured, so a lookup a scrolled-away page started still finishes for the next one.
        let task = Task { () -> Source? in
            await slots.acquire(key, foreground: foreground)
            defer { slots.release() }
            return await lookup(videoID: videoID, maxHeight: maxHeight, purpose: purpose)
        }
        running[key] = task
        let found = await task.value
        running[key] = nil
        if let found {
            cache[key] = (found, expiry(of: found))
            if cache.count > 96 { cache = cache.filter { $0.value.until > Date() } }
        }
        return found
    }

    /// Forgets a cached result, so the next request looks again (after a clip fails to play).
    static func invalidate(_ videoID: String, purpose: Purpose = .clip) {
        cache[key(videoID, purpose)] = nil
    }

    private static func key(_ videoID: String, _ purpose: Purpose) -> String { "\(videoID)#\(purpose.rawValue)" }

    /// googlevideo links carry their expiry (`expire`, Unix seconds); keep a minute's margin, and
    /// never more than three hours.
    private static func expiry(of source: Source) -> Date {
        var until = Date().addingTimeInterval(3 * 3600)
        for url in [source.video, source.audio, source.muxed].compactMap({ $0 }) {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let raw = items.first(where: { $0.name == "expire" })?.value, let seconds = TimeInterval(raw) {
                until = min(until, Date(timeIntervalSince1970: seconds - 60))
            }
            // Path-style manifests (/expire/1700000000/...).
            let parts = url.pathComponents
            if let index = parts.firstIndex(of: "expire"), index + 1 < parts.count, let seconds = TimeInterval(parts[index + 1]) {
                until = min(until, Date(timeIntervalSince1970: seconds - 60))
            }
        }
        return until
    }

    private static func lookup(videoID: String, maxHeight: Int, purpose: Purpose) async -> Source? {
        let started = Date()
        func done(_ source: Source, via: String) -> Source {
            Log.info("YouTube \(videoID) [\(purpose.rawValue)]: \(source.height.map { "\($0)p" } ?? "?")\(source.audio != nil ? " + audio" : "") via \(via) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s", "youtube")
            return source
        }

        // 1. Direct, the Flutter app's ladder.
        let need: YouTubeClient.StreamNeed = purpose == .clip ? .single : .pair
        if let direct = await YouTubeClient.shared.streams(videoID: videoID, maxHeight: maxHeight, need: need) {
            return done(Source(video: direct.video, audio: direct.audio, muxed: direct.single, height: direct.height),
                        via: direct.client)
        }

        // 2. Cobalt. Its tunnels have no byte ranges, which Apple's player needs.
        if let relay = await cobalt.resolve(videoID: videoID, maxHeight: maxHeight) {
            let direct = relay.host?.hasSuffix(".googlevideo.com") == true
            if purpose == .player || direct {
                return done(Source(video: relay, audio: nil, muxed: direct ? relay : nil, height: nil), via: "cobalt")
            }
        }

        // 3. YouTubeKit, slow but thorough.
        let streams: [YouTubeKit.Stream]
        do {
            streams = try await YouTube(videoID: videoID, methods: [.local, .remote]).streams
        } catch {
            Log.error("YouTube \(videoID): nothing found (YouTubeKit: \(Log.describe(error)))", "youtube")
            return nil
        }
        let muxed = streams.filterVideoAndAudio().filter { $0.isNativelyPlayable && $0.fileExtension == .mp4 }.highestResolutionStream()
        if purpose == .clip {
            guard let muxed else {
                Log.error("YouTube \(videoID): no single file to play (YouTubeKit gave \(streams.count) streams)", "youtube")
                return nil
            }
            try? await muxed.waitUntilAvailable()
            return done(Source(video: muxed.url, audio: nil, muxed: muxed.url, height: muxed.videoResolution), via: "YouTubeKit")
        }
        // mpv decodes anything; prefer MP4 (H.264/AV1) for hardware decoding, WebM only if that's all there is.
        let videoOnly = streams.filterVideoOnly().filter { ($0.videoResolution ?? 0) <= maxHeight }
        let video = videoOnly.filter { $0.fileExtension == .mp4 }.highestResolutionStream() ?? videoOnly.highestResolutionStream()
        let audioOnly = streams.filterAudioOnly()
        let audio = audioOnly.filter { $0.fileExtension == .m4a }.highestAudioBitrateStream() ?? audioOnly.highestAudioBitrateStream()
        if let video, let audio, (video.videoResolution ?? 0) > (muxed?.videoResolution ?? 0) {
            try? await video.waitUntilAvailable()
            return done(Source(video: video.url, audio: audio.url, muxed: muxed?.url, height: video.videoResolution), via: "YouTubeKit")
        }
        if let muxed {
            try? await muxed.waitUntilAvailable()
            return done(Source(video: muxed.url, audio: nil, muxed: muxed.url, height: muxed.videoResolution), via: "YouTubeKit")
        }
        Log.error("YouTube \(videoID): \(streams.count) streams, none usable", "youtube")
        return nil
    }

    private static let cobalt = CobaltClient()

    /// A request for the app's player: the video plays as a clip (no progress or Trakt).
    static func request(videoID: String, item: MediaItem, title: String) async -> PlaybackRequest? {
        guard let source = await source(videoID: videoID) else { return nil }
        return PlaybackRequest(url: source.video, item: item, episodeTitle: nil, sourceLabel: title,
                               audioURL: source.audio, clip: true)
    }
}

/// At most `limit` lookups at once. Waiting lookups for what is on screen go before ones started
/// ahead of time, and a waiting lookup can be moved up when its clip comes on screen.
@MainActor
private final class LookupSlots {
    private let limit: Int
    private var active = 0
    private var foreground: [(key: String, resume: CheckedContinuation<Void, Never>)] = []
    private var background: [(key: String, resume: CheckedContinuation<Void, Never>)] = []

    init(limit: Int) { self.limit = limit }

    func acquire(_ key: String, foreground isForeground: Bool) async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            if isForeground {
                foreground.append((key, continuation))
            } else {
                background.append((key, continuation))
            }
        }
    }

    func release() {
        if !foreground.isEmpty {
            foreground.removeFirst().resume.resume()
        } else if !background.isEmpty {
            background.removeFirst().resume.resume()
        } else {
            active -= 1
        }
    }

    func promote(_ key: String) {
        guard let index = background.firstIndex(where: { $0.key == key }) else { return }
        foreground.insert(background.remove(at: index), at: 0)
    }
}
