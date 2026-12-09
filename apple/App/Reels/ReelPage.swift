import AVKit
import SwiftUI
import NextupKit

/// One page of the feed: the clip filling the screen, with the title, scores and a link to its page.
struct ReelPage: View {
    @Environment(AppModel.self) private var model
    let feed: ReelsFeed
    let reel: Reel
    let isCurrent: Bool
    /// The screen's safe area, which the page itself extends under.
    let insets: EdgeInsets
    private var asset: AVAsset? { feed.asset(for: reel) }
    private var failed: Bool { feed.hasFailed(reel) }
    private func retry() { Task { await feed.retry(reel) } }
    @State private var player: AVPlayer?
    @State private var paused = false
    @State private var boosted = false
    @State private var looper: NSObjectProtocol?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ArtworkImage(url: reel.item.backdropURL ?? reel.item.posterURL)
                .opacity(player == nil ? 1 : 0)
            if let player {
                PlayerLayer(player: player)
                    .contentShape(Rectangle())
                    .onTapGesture { togglePause() }
                    // Press and hold for 2×, as in the main player.
                    .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 12) {
                        guard !paused else { return }
                        player.rate = 2
                        boosted = true
                    } onPressingChanged: { pressing in
                        if !pressing, boosted {
                            boosted = false
                            if !paused { player.rate = 1 }
                        }
                    }
            }
            if paused {
                Image(systemName: "play.fill").font(.system(size: 56)).foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            if failed {
                VStack(spacing: 12) {
                    Label("This clip isn't available.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Try Again") { retry() }
                        .buttonStyle(.glass)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if asset == nil && isCurrent {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            if boosted {
                Label("2×", systemImage: "forward.fill")
                    .font(.headline).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, insets.top + 12)
                    .allowsHitTesting(false)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    if let logo = reel.logo {
                        AsyncImage(url: logo) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            Text(reel.item.title).font(.title2.bold())
                        }
                        .frame(maxWidth: 240, maxHeight: 80, alignment: .bottomLeading)
                        .accessibilityLabel(reel.item.title)
                    } else {
                        Text(reel.item.title).font(.title2.bold())
                    }
                    // The row's space is kept while the scores load, so nothing jumps when they arrive.
                    if model.hasRatingProvider || !(feed.ratings(for: reel) ?? []).isEmpty {
                        Group {
                            if let ratings = feed.ratings(for: reel), !ratings.isEmpty {
                                RatingsRow(ratings: ratings).transition(.opacity)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(height: 22, alignment: .leading)
                        .animation(.easeOut(duration: 0.2), value: feed.ratings(for: reel)?.count)
                    }
                    Text([reel.item.year.map(String.init), reel.clipName].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if !reel.item.overview.isEmpty {
                        Text(reel.item.overview).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    NavigationLink(value: reel.item) {
                        Label(reel.item.kind == .movie ? "View Movie" : "View Series", systemImage: "info.circle")
                    }
                    .buttonStyle(.glass)
                    .padding(.top, 4)
                }
                Spacer(minLength: 0)
                VStack(spacing: 14) {
                    Button { model.toggleWatchlist(reel.item) } label: {
                        Label("Watchlist", systemImage: model.isOnWatchlist(reel.item) ? "bookmark.fill" : "bookmark")
                    }
                    Button { model.toggleFavorite(reel.item) } label: {
                        Label("Favorite", systemImage: model.isFavorite(reel.item) ? "heart.fill" : "heart")
                    }
                    if let imdb = reel.item.imdbID, let url = URL(string: "https://www.imdb.com/title/\(imdb)/") {
                        ShareLink(item: url, subject: Text(reel.item.title)) { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, insets.bottom + 16) // clear of the tab bar
        }
        .clipped()
        .contextMenu { TitleContextMenu(item: reel.item) }
        .onChange(of: isCurrent, initial: true) { _, now in now ? start() : stop() }
        .onChange(of: asset) { _, _ in if isCurrent { start() } }
        .onDisappear { stop() }
    }

    @MainActor private static var audioReady = false

    private func start() {
        guard let asset else { return }
        if player == nil {
            #if os(iOS)
            // Play with sound even when the ring switch is on silent. Once: activating the session
            // is slow and used to hitch the swipe.
            if !Self.audioReady {
                Self.audioReady = true
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try? AVAudioSession.sharedInstance().setActive(true)
            }
            #endif
            let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            player.isMuted = false
            player.actionAtItemEnd = .none
            looper = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                            object: player.currentItem, queue: .main) { _ in
                player.seek(to: .zero)
                player.play()
            }
            self.player = player
        }
        paused = false
        player?.play()
    }

    private func stop() {
        player?.pause()
        if let looper { NotificationCenter.default.removeObserver(looper) }
        looper = nil
        player = nil
        paused = false
    }

    private func togglePause() {
        guard let player else { return }
        if player.timeControlStatus == .paused { player.play(); paused = false } else { player.pause(); paused = true }
    }
}

/// A bare `AVPlayerLayer`: video only, no controls, filling the page.
private struct PlayerLayer {
    let player: AVPlayer
}

#if os(iOS)
extension PlayerLayer: UIViewRepresentable {
    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
#else
extension PlayerLayer: NSViewRepresentable {
    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = playerLayer
            playerLayer.videoGravity = .resizeAspectFill
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
#endif
