import SwiftUI
#if os(iOS)
import AVFoundation
#endif

#if os(iOS)
/// Hosts the renderer's display layer, sized to the view.
struct MPVVideoView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> HostView { HostView(videoLayer: layer) }
    func updateUIView(_ view: HostView, context: Context) {}

    final class HostView: UIView {
        let videoLayer: AVSampleBufferDisplayLayer
        init(videoLayer: AVSampleBufferDisplayLayer) {
            self.videoLayer = videoLayer
            super.init(frame: .zero)
            backgroundColor = .black
            videoLayer.removeFromSuperlayer()
            layer.addSublayer(videoLayer)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.frame = bounds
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
            CATransaction.commit()
        }
    }
}
#endif
