import SwiftUI
#if os(iOS)
import AVFoundation
#endif

/// Where the picture goes inside the player: the video's own shape, fitted (or, zoomed, filling and
/// cropped) and centred, like `AVPlayerLayer`'s video gravity.
///
/// mpv's layer is sized to the picture rather than the screen. A frame mpv drew before a rotation then
/// only scales up or down as the layer animates to its new frame; it never stretches. mpv picks up the
/// new drawable on its next frame (and, when paused, after `MPVPlayer.redrawIfPaused`).
enum VideoGravity {
    static func rect(for video: CGSize?, in bounds: CGRect, fill: Bool) -> CGRect {
        guard let video, video.width > 0, video.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let widthScale = bounds.width / video.width, heightScale = bounds.height / video.height
        let scale = fill ? max(widthScale, heightScale) : min(widthScale, heightScale)
        let size = CGSize(width: (video.width * scale).rounded(), height: (video.height * scale).rounded())
        return CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }

    static func drawableSize(for rect: CGRect, scale: CGFloat) -> CGSize {
        CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
    }
}

#if os(iOS)
/// Hosts mpv's video layer, with the Picture in Picture layer underneath it: that one only shows
/// frames while Picture in Picture runs, but has to be on screen for the system to start it.
struct MPVVideoView: UIViewRepresentable {
    let player: MPVPlayer

    func makeUIView(context: Context) -> HostView {
        let view = HostView(videoLayer: player.layer, pictureInPictureLayer: player.renderer?.displayLayer)
        view.onDrawableChange = { [weak player] in player?.redrawIfPaused() }
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        guard view.videoSize != player.videoSize || view.fills != player.fillsScreen else { return }
        let animated = view.videoSize != nil && view.fills != player.fillsScreen
        view.videoSize = player.videoSize
        view.fills = player.fillsScreen
        if animated {
            UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                view.setNeedsLayout()
                view.layoutIfNeeded()
            }
        } else {
            view.setNeedsLayout()
        }
    }

    final class HostView: UIView {
        let videoLayer: MPVMetalLayer
        let pictureInPictureLayer: AVSampleBufferDisplayLayer?
        var videoSize: CGSize?
        var fills = false
        var onDrawableChange: (() -> Void)?
        private var redraw: DispatchWorkItem?

        init(videoLayer: MPVMetalLayer, pictureInPictureLayer: AVSampleBufferDisplayLayer?) {
            self.videoLayer = videoLayer
            self.pictureInPictureLayer = pictureInPictureLayer
            super.init(frame: .zero)
            backgroundColor = .black
            clipsToBounds = true
            if let pictureInPictureLayer {
                pictureInPictureLayer.removeFromSuperlayer()
                layer.addSublayer(pictureInPictureLayer)
            }
            videoLayer.removeFromSuperlayer()
            videoLayer.contentsScale = UIScreen.main.nativeScale
            videoLayer.contentsGravity = .resize
            videoLayer.framebufferOnly = true
            videoLayer.backgroundColor = UIColor.black.cgColor
            layer.addSublayer(videoLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            let target = VideoGravity.rect(for: videoSize, in: bounds, fill: fills)
            // Inside a rotation (or the zoom animation) the layer moves with the views, on their curve;
            // otherwise it snaps into place.
            let duration = UIView.inheritedAnimationDuration
            CATransaction.begin()
            if duration > 0 {
                CATransaction.setAnimationDuration(duration)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            } else {
                CATransaction.setDisableActions(true)
            }
            videoLayer.frame = target
            pictureInPictureLayer?.frame = bounds
            CATransaction.commit()

            let drawable = VideoGravity.drawableSize(for: target, scale: videoLayer.contentsScale)
            guard drawable != videoLayer.drawableSize else { return }
            videoLayer.drawableSize = drawable
            // Once the views settle, have mpv draw a paused frame again at the new size.
            redraw?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.onDrawableChange?() }
            redraw = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05, execute: work)
        }
    }
}
#else
struct MPVVideoView: NSViewRepresentable {
    let player: MPVPlayer

    func makeNSView(context: Context) -> HostView {
        let view = HostView(videoLayer: player.layer)
        view.onDrawableChange = { [weak player] in player?.redrawIfPaused() }
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        guard view.videoSize != player.videoSize || view.fills != player.fillsScreen else { return }
        view.videoSize = player.videoSize
        view.fills = player.fillsScreen
        view.needsLayout = true
    }

    final class HostView: NSView {
        let videoLayer: MPVMetalLayer
        var videoSize: CGSize?
        var fills = false
        var onDrawableChange: (() -> Void)?
        private var redraw: DispatchWorkItem?

        init(videoLayer: MPVMetalLayer) {
            self.videoLayer = videoLayer
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.masksToBounds = true
            videoLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            videoLayer.contentsGravity = .resize
            videoLayer.framebufferOnly = true
            layer?.addSublayer(videoLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            videoLayer.contentsScale = window?.backingScaleFactor ?? videoLayer.contentsScale
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let target = VideoGravity.rect(for: videoSize, in: bounds, fill: fills)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.frame = target
            CATransaction.commit()
            let drawable = VideoGravity.drawableSize(for: target, scale: videoLayer.contentsScale)
            guard drawable != videoLayer.drawableSize else { return }
            videoLayer.drawableSize = drawable
            redraw?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.onDrawableChange?() }
            redraw = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        }
    }
}
#endif
