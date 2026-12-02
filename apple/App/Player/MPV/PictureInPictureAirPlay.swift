#if os(iOS)
import AVFoundation
import AVKit
import SwiftUI
import NextupKit

/// Runs `body` on the main actor from a system callback, which AVKit makes on the main thread.
private func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T {
    if Thread.isMainThread { return MainActor.assumeIsolated { body() } }
    return DispatchQueue.main.sync { MainActor.assumeIsolated { body() } }
}

// MARK: - Picture in Picture

/// The system Picture in Picture for mpv's picture: the renderer's `AVSampleBufferDisplayLayer` is the
/// source, and mpv answers the play, pause and skip buttons. It also starts by itself when you leave
/// the app while a video plays.
@MainActor
@Observable
final class PictureInPicture: NSObject {
    private(set) var isActive = false
    private(set) var isPossible = false

    /// Picture in Picture started: the full-screen player can step aside.
    @ObservationIgnored var onStart: (() -> Void)?
    /// The person tapped "back to full screen"; call the handler once the player is on screen.
    @ObservationIgnored var onRestore: ((@escaping (Bool) -> Void) -> Void)?
    /// Picture in Picture ended.
    @ObservationIgnored var onStop: (() -> Void)?

    @ObservationIgnored private weak var player: MPVPlayer?
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var possibleObservation: NSKeyValueObservation?

    init(player: MPVPlayer) {
        self.player = player
        super.init()
        guard AVPictureInPictureController.isPictureInPictureSupported(), let layer = player.renderer?.displayLayer else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
            let possible = controller.isPictureInPicturePossible
            Task { @MainActor in self?.isPossible = possible }
        }
        self.controller = controller
    }

    func start() { controller?.startPictureInPicture() }
    func stop() { controller?.stopPictureInPicture() }

    /// The play/pause state or the length changed.
    func invalidate() { controller?.invalidatePlaybackState() }

    func invalidateController() {
        possibleObservation = nil
        if isActive { controller?.stopPictureInPicture() }
        controller?.delegate = nil
        controller = nil
    }

    fileprivate func started() {
        isActive = true
        onStart?()
    }

    fileprivate func stopped() {
        isActive = false
        // Back to the GPU only once the app is on screen; otherwise when it becomes active.
        if UIApplication.shared.applicationState == .active { player?.renderer?.setMode(.gpu) }
        onStop?()
    }
}

extension PictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        // The floating window keeps running in the background, where only CPU drawing is allowed.
        onMain { player?.renderer?.setMode(.cpu) }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { started() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        onMain {
            Log.error("Picture in Picture: \(Log.describe(error))", "player")
            if UIApplication.shared.applicationState == .active { player?.renderer?.setMode(.gpu) }
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { stopped() }
    }

    nonisolated func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        onMain {
            if let onRestore { onRestore(completionHandler) } else { completionHandler(true) }
        }
    }
}

extension PictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        onMain { if playing { player?.play() } else { player?.pause() } }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        onMain {
            let duration = player?.duration ?? 0
            guard duration > 0 else { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
            return CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
        }
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        onMain { player?.isPaused ?? true }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        onMain { player?.skip(skipInterval.seconds) }
        completionHandler()
    }
}

// MARK: - AirPlay

/// AirPlay for mpv. Sound follows the AirPlay route on its own. For the picture:
/// - Streams an Apple TV can play itself (MP4, MOV, HLS) are handed to the TV as real AirPlay video.
///   The TV fetches the stream, and the phone's controls drive it.
/// - Other files (MKV, DTS) stay in mpv; Screen Mirroring shows them on the TV.
///
/// The handoff tries a muted `AVPlayer` on the new route and keeps it only if the system moves its
/// video to the TV, so AirPlay speakers keep playing through mpv.
@MainActor
@Observable
final class AirPlayHandoff {
    /// The video is playing on the TV.
    private(set) var isActive = false
    private(set) var routeName: String?
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPaused = false

    @ObservationIgnored var url: URL
    @ObservationIgnored private weak var player: MPVPlayer?
    @ObservationIgnored private var tv: AVPlayer?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var externalObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var probeTask: Task<Void, Never>?

    init(player: MPVPlayer, url: URL) {
        self.player = player
        self.url = url
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// File types an Apple TV plays on its own.
    static func canStream(_ url: URL) -> Bool {
        !url.isFileURL && ["mp4", "m4v", "mov", "m3u8", ""].contains(url.pathExtension.lowercased())
    }

    /// Checks the audio route; called when it changes and once the file has loaded.
    func refresh() {
        let airPlay = AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }
        routeName = airPlay?.portName
        if airPlay != nil, tv == nil, Self.canStream(url), player?.isLoaded == true {
            probe()
        } else if airPlay == nil, tv != nil {
            returnToPhone()
        }
    }

    private func probe() {
        guard let player else { return }
        Log.info("AirPlay to \(routeName ?? "-"): trying the TV", "player")
        let tv = AVPlayer(url: url)
        tv.allowsExternalPlayback = true
        tv.usesExternalPlaybackWhileExternalScreenIsActive = true
        tv.isMuted = true
        tv.seek(to: CMTime(seconds: player.position, preferredTimescale: 600))
        tv.play()
        externalObservation = tv.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] tv, _ in
            let active = tv.isExternalPlaybackActive
            Task { @MainActor in self?.externalChanged(active) }
        }
        timeObserver = tv.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readTime() }
        }
        self.tv = tv
        // An AirPlay speaker never takes the picture; let the probe go.
        probeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !Task.isCancelled, !self.isActive else { return }
            self.discard()
        }
    }

    private func externalChanged(_ active: Bool) {
        guard let tv, let player else { return }
        if active, !isActive {
            isActive = true
            probeTask?.cancel()
            tv.seek(to: CMTime(seconds: player.position, preferredTimescale: 600))
            tv.isMuted = false
            if player.isPaused { tv.pause() }
            player.pause()
            Log.info("AirPlay video on \(routeName ?? "the TV")", "player")
        } else if !active, isActive {
            returnToPhone()
        }
    }

    private func readTime() {
        guard let tv else { return }
        let now = tv.currentTime().seconds
        if now.isFinite { position = now }
        if let length = tv.currentItem?.duration.seconds, length.isFinite { duration = length }
        isPaused = tv.timeControlStatus == .paused
    }

    func togglePause() {
        guard let tv else { return }
        if tv.timeControlStatus == .paused { tv.play() } else { tv.pause() }
        readTime()
    }

    func seek(to seconds: Double) {
        tv?.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
        position = seconds
    }

    /// The TV went away: mpv continues on the phone where the TV was.
    func returnToPhone() {
        guard isActive else { discard(); return }
        let resumeAt = position, wasPlaying = !isPaused
        discard()
        player?.seek(to: resumeAt)
        if wasPlaying { player?.play() }
        Log.info("AirPlay ended at \(Int(resumeAt)) s", "player")
    }

    func stop() {
        discard()
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
    }

    private func discard() {
        probeTask?.cancel()
        externalObservation = nil
        if let timeObserver { tv?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        tv?.pause()
        tv = nil
        isActive = false
    }
}

/// The system AirPlay button; it prefers TVs over speakers in its list.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif
