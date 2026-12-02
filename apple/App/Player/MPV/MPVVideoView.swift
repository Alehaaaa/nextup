import SwiftUI
#if os(iOS)
import AVFoundation
#endif

#if os(iOS)
/// Hosts mpv's video layer, with the Picture in Picture layer underneath it: that one only shows
/// frames while Picture in Picture runs, but has to be on screen for the system to start it.
struct MPVVideoView: UIViewRepresentable {
    let layer: MPVMetalLayer
    let pictureInPictureLayer: AVSampleBufferDisplayLayer?

    func makeUIView(context: Context) -> HostView { HostView(videoLayer: layer, pictureInPictureLayer: pictureInPictureLayer) }
    func updateUIView(_ view: HostView, context: Context) {}

    final class HostView: UIView {
        let videoLayer: MPVMetalLayer
        let pictureInPictureLayer: AVSampleBufferDisplayLayer?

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
            // A sublayer's drawable doesn't follow its frame: without this, mpv keeps drawing at the old
            // size after a rotation and the picture comes out squashed or black.
            videoLayer.drawableSize = CGSize(width: bounds.width * videoLayer.contentsScale,
                                             height: bounds.height * videoLayer.contentsScale)
            CATransaction.commit()
        }
    }
}
#else
struct MPVVideoView: NSViewRepresentable {
    let layer: MPVMetalLayer

    func makeNSView(context: Context) -> HostView { HostView(videoLayer: layer) }
    func updateNSView(_ view: HostView, context: Context) {}

    final class HostView: NSView {
        let videoLayer: MPVMetalLayer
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
            videoLayer.drawableSize = CGSize(width: bounds.width * videoLayer.contentsScale,
                                             height: bounds.height * videoLayer.contentsScale)
            CATransaction.commit()
        }
    }
}
#endif
