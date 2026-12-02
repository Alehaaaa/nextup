import AVFoundation
import NextupKit
import YouTubeKit

/// YouTube playback built on YouTubeKit (github.com/alexeichhorn/YouTubeKit), a maintained Swift
/// port of the pytube/yt-dlp extraction: it runs YouTube's player script locally (signature and
/// throttling parameters solved in JavaScriptCore) and, when YouTube changes something before the
/// library catches up, falls back to its remote yt-dlp worker, which still fetches through the
/// device so the links stay playable here.
///
/// As in the original Nextup app, trailers and YouTube videos play in mpv (the app's own player)
/// with the HD video stream and the audio stream side by side; Clips play the single muxed file in
/// Apple's player, which pages smoothly. Lookups are shared while running, kept for three hours,
/// and started early (title pages prefetch their trailer), so pressing play is instant.
@MainActor
enum YouTubePlayback {
    struct Source {
        /// Best video up to 1080p (no sound) and the best audio, for mpv.
        var video: URL
        var audio: URL?
        /// Sound and picture in one file (usually 360p), for Apple's player.
        var muxed: URL?
        var height: Int?
    }

    private static var cache: [String: (source: Source, at: Date)] = [:]
    private static var running: [String: Task<Source?, Never>] = [:]

    /// Starts the lookup now so a later `source` returns at once.
    static func prefetch(_ videoID: String) {
        Task { _ = await source(videoID: videoID) }
    }

    /// The streams for a video, or nil when YouTube has nothing playable.
    static func source(videoID: String, maxHeight: Int = 1080) async -> Source? {
        if let hit = cache[videoID], Date().timeIntervalSince(hit.at) < 3 * 3600 { return hit.source }
        if let task = running[videoID] { return await task.value }
        // Unstructured, so a lookup a scrolled-away page started still finishes for the next one.
        let task = Task { await lookup(videoID: videoID, maxHeight: maxHeight) }
        running[videoID] = task
        let found = await task.value
        running[videoID] = nil
        if let found { cache[videoID] = (found, Date()) }
        return found
    }

    private static func lookup(videoID: String, maxHeight: Int) async -> Source? {
        let started = Date()
        let streams: [YouTubeKit.Stream]
        do {
            streams = try await YouTube(videoID: videoID, methods: [.local, .remote]).streams
        } catch {
            Log.error("YouTubeKit \(videoID): \(Log.describe(error))", "youtube")
            return nil
        }
        let muxed = streams.filterVideoAndAudio().filter { $0.isNativelyPlayable && $0.fileExtension == .mp4 }.highestResolutionStream()
        // mpv decodes anything; prefer MP4 (H.264/AV1) for hardware decoding, WebM only if that's all there is.
        let videoOnly = streams.filterVideoOnly().filter { ($0.videoResolution ?? 0) <= maxHeight }
        let video = videoOnly.filter { $0.fileExtension == .mp4 }.highestResolutionStream() ?? videoOnly.highestResolutionStream()
        let audioOnly = streams.filterAudioOnly()
        let audio = audioOnly.filter { $0.fileExtension == .m4a }.highestAudioBitrateStream() ?? audioOnly.highestAudioBitrateStream()

        let source: Source
        if let video, let audio, (video.videoResolution ?? 0) > (muxed?.videoResolution ?? 0) {
            try? await video.waitUntilAvailable()
            source = Source(video: video.url, audio: audio.url, muxed: muxed?.url, height: video.videoResolution)
        } else if let muxed {
            try? await muxed.waitUntilAvailable()
            source = Source(video: muxed.url, audio: nil, muxed: muxed.url, height: muxed.videoResolution)
        } else {
            Log.error("YouTubeKit \(videoID): \(streams.count) streams, none usable", "youtube")
            return nil
        }
        Log.info("YouTube \(videoID): \(source.height.map { "\($0)p" } ?? "?")\(source.audio != nil ? " + audio" : "")\(source.muxed != nil ? ", muxed" : "") in \(String(format: "%.1f", Date().timeIntervalSince(started))) s", "youtube")
        return source
    }

    /// A request for the app's player: the video plays as a clip (no progress or Trakt).
    static func request(videoID: String, item: MediaItem, title: String) async -> PlaybackRequest? {
        guard let source = await source(videoID: videoID) else { return nil }
        return PlaybackRequest(url: source.video, item: item, episodeTitle: nil, sourceLabel: title,
                               audioURL: source.audio, clip: true)
    }
}
