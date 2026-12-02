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
#endif
