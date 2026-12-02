import AVFoundation
import NextupKit
import YouTubeKit

/// YouTube playback built on YouTubeKit (github.com/alexeichhorn/YouTubeKit), a maintained Swift
/// port of the pytube/yt-dlp extraction: it runs YouTube's player script locally (signature and
/// throttling parameters solved in JavaScriptCore) and, when YouTube changes something before the
/// library catches up, falls back to its remote yt-dlp worker, which still fetches through the
/// device so the links stay playable here.
///
/// YouTube only muxes audio and video up to 360p, so for HD the best natively decodable video
/// stream (up to 1080p) and the best AAC audio are joined in an `AVMutableComposition` that
/// Apple's player plays like one file. If that fails, the muxed stream plays instead.
@MainActor
enum YouTubePlayback {
    struct Source {
        var video: URL
        var audio: URL?
        var muxed: URL?
        var height: Int?
    }

    private static var cache: [String: (source: Source, at: Date)] = [:]

    /// The streams for a video, or nil when YouTube has nothing Apple's player can open.
    static func source(videoID: String, maxHeight: Int = 1080) async -> Source? {
        if let hit = cache[videoID], Date().timeIntervalSince(hit.at) < 3 * 3600 { return hit.source }
        let streams: [YouTubeKit.Stream]
        do {
            streams = try await YouTube(videoID: videoID, methods: [.local, .remote]).streams
        } catch {
            Log.error("YouTubeKit \(videoID): \(Log.describe(error))", "youtube")
            return nil
        }
        let playable = streams.filter(\.isNativelyPlayable)
        let muxed = playable.filterVideoAndAudio().filter { $0.fileExtension == .mp4 }.highestResolutionStream()
        let video = playable.filterVideoOnly()
            .filter { $0.fileExtension == .mp4 && ($0.videoResolution ?? 0) <= maxHeight }
            .highestResolutionStream()
        let audio = playable.filterAudioOnly().filter { $0.fileExtension == .m4a }.highestAudioBitrateStream()

        let source: Source
        if let video, let audio, (video.videoResolution ?? 0) > (muxed?.videoResolution ?? 0) {
            try? await video.waitUntilAvailable()
            source = Source(video: video.url, audio: audio.url, muxed: muxed?.url, height: video.videoResolution)
        } else if let muxed {
            try? await muxed.waitUntilAvailable()
            source = Source(video: muxed.url, audio: nil, muxed: muxed.url, height: muxed.videoResolution)
        } else {
            Log.error("YouTubeKit \(videoID): \(streams.count) streams, none playable here", "youtube")
            return nil
        }
        Log.info("YouTube \(videoID): \(source.height.map { "\($0)p" } ?? "?")\(source.audio != nil ? " (video + audio)" : "")", "youtube")
        cache[videoID] = (source, Date())
        return source
    }

    /// Something `AVPlayerItem(asset:)` takes: one file, or video and audio joined.
    static func asset(videoID: String, maxHeight: Int = 1080) async -> AVAsset? {
        guard let source = await source(videoID: videoID, maxHeight: maxHeight) else { return nil }
        guard let audioURL = source.audio else { return AVURLAsset(url: source.video) }
        if let joined = await join(video: source.video, audio: audioURL) { return joined }
        Log.error("YouTube \(videoID): couldn't join HD video and audio, playing the muxed stream", "youtube")
        return source.muxed.map { AVURLAsset(url: $0) }
    }

    private static func join(video: URL, audio: URL) async -> AVAsset? {
        let videoAsset = AVURLAsset(url: video), audioAsset = AVURLAsset(url: audio)
        do {
            async let videoTracks = videoAsset.loadTracks(withMediaType: .video)
            async let audioTracks = audioAsset.loadTracks(withMediaType: .audio)
            async let videoDuration = videoAsset.load(.duration)
            async let audioDuration = audioAsset.load(.duration)
            guard let videoTrack = try await videoTracks.first, let audioTrack = try await audioTracks.first else { return nil }
            let duration = try await videoDuration
            let audioLength = try await audioDuration
            guard duration.isNumeric, duration > .zero else { return nil }

            let composition = AVMutableComposition()
            let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            try v?.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: videoTrack, at: .zero)
            v?.preferredTransform = try await videoTrack.load(.preferredTransform)
            let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            let audioRange = audioLength.isNumeric ? CMTimeMinimum(duration, audioLength) : duration
            try a?.insertTimeRange(CMTimeRange(start: .zero, duration: audioRange), of: audioTrack, at: .zero)
            return composition
        } catch {
            Log.error("YouTube join: \(Log.describe(error))", "youtube")
            return nil
        }
    }
}
