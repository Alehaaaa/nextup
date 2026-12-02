import AVKit
import SwiftUI
import WebKit
import NextupKit

/// A short video (trailer, clip, YouTube) played in the app with the system player, outside the
/// main player so it never touches Continue Watching or trackers.
struct InAppVideo: Identifiable, Hashable {
    /// A file or HLS stream for the system player.
    var url: URL?
    /// Otherwise YouTube's own embedded player, when YouTube won't hand out a stream.
    var youTubeID: String?
    let title: String
    var id: String { url?.absoluteString ?? youTubeID ?? title }

    init(url: URL, title: String) {
        self.url = url
        self.title = title
    }

    init(youTubeID: String, title: String) {
        self.youTubeID = youTubeID
        self.title = title
    }
}

/// The system player with its own controls, Picture in Picture and AirPlay.
struct InAppVideoPlayer: View {
    let video: InAppVideo
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    /// YouTube gave nothing Apple's player opens: its embedded player instead.
    @State private var useEmbed = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player).ignoresSafeArea()
            } else if useEmbed, let id = video.youTubeID {
                YouTubeEmbedView(videoID: id).ignoresSafeArea(edges: .bottom)
            } else {
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            #if os(iOS)
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .accessibilityLabel("Close")
                .padding()
            #endif
        }
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(minWidth: 800, minHeight: 450)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        #endif
        .onAppear {
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            if let url = video.url { start(AVPlayerItem(url: url)) }
        }
        .task {
            guard video.url == nil, let id = video.youTubeID else { return }
            if let asset = await YouTubePlayback.asset(videoID: id) {
                start(AVPlayerItem(asset: asset))
            } else {
                useEmbed = true
            }
        }
        .onDisappear { player?.pause(); player = nil }
    }

    private func start(_ item: AVPlayerItem) {
        let player = AVPlayer(playerItem: item)
        self.player = player
        player.play()
    }
}

extension View {
    /// Shows `video` full screen on iPhone and iPad, in a sheet on the Mac.
    func inAppVideo(_ video: Binding<InAppVideo?>) -> some View {
        #if os(iOS)
        fullScreenCover(item: video) { InAppVideoPlayer(video: $0) }
        #else
        sheet(item: video) { InAppVideoPlayer(video: $0) }
        #endif
    }
}

/// YouTube's own embedded player in a web view: always plays what YouTube allows embedding,
/// even when its apps' stream API refuses an anonymous client.
struct YouTubeEmbedView {
    let videoID: String
    var autoplay = true

    static func html(videoID: String, autoplay: Bool) -> String {
        let query = "autoplay=\(autoplay ? 1 : 0)&playsinline=1&rel=0&modestbranding=1&origin=https://www.youtube.com"
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <style>html,body{margin:0;height:100%;background:#000}iframe{position:fixed;inset:0;width:100%;height:100%;border:0}</style>
        </head><body><iframe src="https://www.youtube.com/embed/\(videoID)?\(query)"
        allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen
        referrerpolicy="strict-origin-when-cross-origin"></iframe></body></html>
        """
    }

    func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        #endif
        config.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: config)
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        #endif
        // A youtube.com base gives the embed the referrer it now insists on (error 152/153 without it).
        view.loadHTMLString(Self.html(videoID: videoID, autoplay: autoplay), baseURL: URL(string: "https://www.youtube.com"))
        return view
    }
}

#if os(iOS)
extension YouTubeEmbedView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView() }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: ()) { view.loadHTMLString("", baseURL: nil) }
}
#else
extension YouTubeEmbedView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView() }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: ()) { view.loadHTMLString("", baseURL: nil) }
}
#endif

extension AppModel {
    /// A title's trailer: YouTube through YouTubeKit when TMDB names one, else IMDb's own file.
    func trailerVideo(title: String, youTubeKey: String?, imdbID: String?) async -> InAppVideo? {
        if let key = youTubeKey { return InAppVideo(youTubeID: key, title: "\(title) Trailer") }
        if let imdbID, let stream = await IMDbTrailer.resolve(imdbID: imdbID) {
            return InAppVideo(url: stream.url, title: "\(title) Trailer")
        }
        return nil
    }
}
