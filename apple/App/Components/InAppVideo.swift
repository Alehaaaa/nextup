import AVKit
import SwiftUI
import NextupKit

/// A short video (trailer, clip, YouTube) played in the app with the system player, outside the
/// main player so it never touches Continue Watching or trackers.
struct InAppVideo: Identifiable, Hashable {
    let url: URL
    let title: String
    var id: URL { url }
}

/// The system player with its own controls, Picture in Picture and AirPlay.
struct InAppVideoPlayer: View {
    let video: InAppVideo
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player).ignoresSafeArea()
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
            let player = AVPlayer(url: video.url)
            self.player = player
            player.play()
        }
        .onDisappear { player?.pause(); player = nil }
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

extension AppModel {
    /// A title's trailer as a stream Apple's player opens: YouTube first, IMDb's own file next.
    func trailerStream(youTubeKey: String?, imdbID: String?) async -> VideoStream? {
        if let key = youTubeKey, let stream = await YouTubeClient.shared.resolve(videoID: key) { return stream }
        if let imdbID, let stream = await IMDbTrailer.resolve(imdbID: imdbID) { return stream }
        return nil
    }
}
