import SwiftUI
#if os(iOS)
import AVFoundation
#endif

// mpv's layer always covers the whole view; mpv itself fits (or, zoomed, crops) the picture inside it.
// After a size change the drawable follows the layer, and once the views settle mpv reconfigures its
// output at the new size (it doesn't notice on its own; see `MPVPlayer.refreshVideoOutput`).

#if os(iOS)
/// Hosts mpv's video layer, with the Picture in Picture layer underneath it: that one only shows
/// frames while Picture in Picture runs, but has to be on screen for the system to start it.
struct MPVVideoView: UIViewRepresentable {
    let player: MPVPlayer

    func makeUIView(context: Context) -> HostView {
        let view = HostView(videoLayer: player.layer, pictureInPictureLayer: player.renderer?.displayLayer)
        view.onResize = { [weak player] in player?.refreshVideoOutput() }
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {}

    final class HostView: UIView {
        let videoLayer: MPVMetalLayer
        let pictureInPictureLayer: AVSampleBufferDisplayLayer?
        var onResize: (() -> Void)?
        private var redraw: DispatchWorkItem?

        init(videoLayer: MPVMetalLayer, pictureInPictureLayer: AVSampleBufferDisplayLayer?) {
            self.videoLayer = videoLayer
            self.pictureInPictureLayer = pictureInPictureLayer
            super.init(frame: .zero)
            backgroundColor = .black
            if let pictureInPictureLayer {
                pictureInPictureLayer.removeFromSuperlayer()
                layer.addSublayer(pictureInPictureLayer)
            }
            videoLayer.removeFromSuperlayer()
            videoLayer.contentsScale = UIScreen.main.nativeScale
            videoLayer.framebufferOnly = true
            videoLayer.backgroundColor = UIColor.black.cgColor
            layer.addSublayer(videoLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pictureInPictureLayer?.frame = bounds
            videoLayer.frame = bounds
            CATransaction.commit()
            let drawable = CGSize(width: (bounds.width * videoLayer.contentsScale).rounded(),
                                  height: (bounds.height * videoLayer.contentsScale).rounded())
            guard drawable != videoLayer.drawableSize else { return }
            videoLayer.drawableSize = drawable
            redraw?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.onResize?() }
            redraw = work
            DispatchQueue.main.asyncAfter(deadline: .now() + UIView.inheritedAnimationDuration + 0.05, execute: work)
        }
    }
}
#else
struct MPVVideoView: NSViewRepresentable {
    let player: MPVPlayer

    func makeNSView(context: Context) -> HostView {
        let view = HostView(videoLayer: player.layer)
        view.onResize = { [weak player] in player?.refreshVideoOutput() }
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {}

    final class HostView: NSView {
        let videoLayer: MPVMetalLayer
        var onResize: (() -> Void)?
        private var redraw: DispatchWorkItem?

        init(videoLayer: MPVMetalLayer) {
            self.videoLayer = videoLayer
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            videoLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            videoLayer.framebufferOnly = true
            layer?.addSublayer(videoLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.frame = bounds
            CATransaction.commit()
            let drawable = CGSize(width: (bounds.width * videoLayer.contentsScale).rounded(),
                                  height: (bounds.height * videoLayer.contentsScale).rounded())
            guard drawable != videoLayer.drawableSize else { return }
            videoLayer.drawableSize = drawable
            redraw?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.onResize?() }
            redraw = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        }
    }
}
#endif
