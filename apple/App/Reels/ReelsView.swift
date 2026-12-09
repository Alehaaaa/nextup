import AVKit
import SwiftUI
import NextupKit

/// One clip in the feed.
struct Reel: Identifiable, Hashable {
    let item: MediaItem
    let clipKey: String
    let clipName: String
    /// The title's logo artwork, shown in place of its name when there is one.
    var logo: URL?
    var id: String { clipKey }
}

/// Builds an endless feed of official scene clips (then featurettes, teasers, trailers) from TMDB,
/// alternating movies and shows, and resolves each clip to MP4 shortly before it is shown.
@MainActor
@Observable
final class ReelsFeed {
    private(set) var reels: [Reel] = []
    private(set) var isLoading = false
    private(set) var message: String?

    // Observed per page: only the page whose clip or ratings arrive redraws, never the whole feed,
    // so an answer landing mid-swipe can't interrupt the scroll.
    private var assets: [String: AVAsset] = [:]
    private var failed: Set<String> = []
    private var ratingsByTitle: [String: [Rating]] = [:]
    @ObservationIgnored private var resolving: Set<String> = []
    @ObservationIgnored private var seenTitles: Set<String> = []
    @ObservationIgnored private var page = 1
    @ObservationIgnored private var ratingsLoading: Set<String> = []

    private static let lists: [TMDBClient.ListKind] = [.trendingMovies, .trendingSeries, .popularMovies, .popularSeries]

    func asset(for reel: Reel) -> AVAsset? { assets[reel.clipKey] }
    func hasFailed(_ reel: Reel) -> Bool { failed.contains(reel.clipKey) }
    func ratings(for reel: Reel) -> [Rating]? { ratingsByTitle[reel.item.id] }

    func loadMore(tmdb: TMDBClient) async {
        guard !isLoading else { return }
        guard tmdb.isConfigured else {
            message = "Clips use TMDB. Add a TMDB token in Settings."
            return
        }
        isLoading = true
        defer { isLoading = false }
        let page = self.page
        self.page += 1

        var titles: [MediaItem] = []
        await withTaskGroup(of: [MediaItem].self) { group in
            for list in Self.lists {
                group.addTask { (try? await tmdb.list(list, page: page)) ?? [] }
            }
            for await batch in group { titles.append(contentsOf: batch) }
        }
        titles = titles.filter { $0.tmdbID != nil && seenTitles.insert($0.id).inserted }.shuffled()

        // Reels join the feed as soon as their clip is known, so the first one plays without
        // waiting for the whole batch (as in the Flutter app). Movies and shows still alternate.
        var waiting: [MediaKind: [Reel]] = [:]
        var lastKind = reels.last?.item.kind
        func nextKind(all: Bool) -> MediaKind? {
            let ready = waiting.filter { !$0.value.isEmpty }.map(\.key)
            if let other = ready.first(where: { $0 != lastKind }) { return other }
            // A second reel of the same kind waits for one of the other kind, unless the batch is
            // done or the feed has nothing to show yet.
            return all || reels.isEmpty ? ready.first : nil
        }
        func flush(all: Bool) {
            while let kind = nextKind(all: all) {
                reels.append(waiting[kind]!.removeFirst())
                lastKind = kind
            }
        }
        await withTaskGroup(of: Reel?.self) { group in
            for title in titles.prefix(16) {
                group.addTask {
                    guard let id = title.tmdbID, let videos = try? await tmdb.videos(kind: title.kind, tmdbID: id),
                          let clip = Self.bestClip(videos) else { return nil }
                    var item = title
                    async let logo = try? await tmdb.logo(kind: title.kind, tmdbID: id)
                    if item.imdbID == nil { item.imdbID = try? await tmdb.externalIMDbID(kind: title.kind, tmdbID: id) }
                    return Reel(item: item, clipKey: clip.key, clipName: clip.name, logo: await logo ?? nil)
                }
            }
            for await reel in group {
                guard let reel else { continue }
                waiting[reel.item.kind, default: []].append(reel)
                flush(all: false)
                if !reels.isEmpty, message != nil { message = nil }
            }
        }
        flush(all: true)
        message = reels.isEmpty ? "No clips found right now. Pull to try again." : nil
    }

    /// A scene from the title itself, else at worst its trailer or teaser. Featurettes, interviews,
    /// premieres and behind-the-scenes pieces are never used, even when TMDB files them as clips.
    nonisolated static func bestClip(_ videos: [TMDBClient.Video]) -> TMDBClient.Video? {
        let order = ["Clip", "Trailer", "Teaser"]
        return videos
            .filter { $0.site == "YouTube" && order.contains($0.type) && CobaltClient.isValidVideoID($0.key) && !isTalk($0.name) }
            .sorted { a, b in
                let ra = order.firstIndex(of: a.type) ?? 9, rb = order.firstIndex(of: b.type) ?? 9
                if ra != rb { return ra < rb }
                return (a.official ?? false) && !(b.official ?? false)
            }
            .first
    }

    /// Names that give away people talking about the film rather than the film.
    nonisolated static func isTalk(_ name: String) -> Bool {
        let lower = name.lowercased()
        let words = ["interview", "premiere", "red carpet", "behind the scenes", "behind-the-scenes", "bts", "featurette",
                     "making of", "q&a", "press", "junket", "the cast", "cast of", "reflects", "talks", "discuss",
                     "explains", "reveals", "on set", "set visit", "reaction", "react", "breakdown", "commentary",
                     "director", "vignette", "first look", "sneak peek at", "panel", "comic-con", "comic con",
                     "podcast", "spotlight", "a look at", "exclusive look", "conversation", "in their words",
                     "sit down", "sits down", "chat", "recap", "review", "honest", "bloopers", "gag reel"]
        return words.contains { word in
            // Whole words only, so "Bts" doesn't hit "subtitles" and "react" doesn't hit "reactor".
            lower.range(of: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b", options: .regularExpression) != nil
        }
    }

    /// Resolves this reel first and the next three alongside, so swiping never waits. The one on
    /// screen jumps ahead of lookups started for later reels.
    /// Ratings load with the clips, so they are already there when a page comes on screen.
    func prepare(around reel: Reel, ratings: @escaping @Sendable @MainActor (MediaItem) async -> [Rating]) async {
        guard let index = reels.firstIndex(of: reel) else { return }
        YouTubePlayback.promote(reel.clipKey)
        let upcoming = Array(reels[index..<min(reels.count, index + 4)])
        await withTaskGroup(of: Void.self) { group in
            for (offset, candidate) in upcoming.enumerated() {
                group.addTask { await self.resolve(candidate, foreground: offset == 0) }
                group.addTask { await self.loadRatings(candidate, ratings) }
            }
        }
    }

    private func loadRatings(_ reel: Reel, _ load: @Sendable @MainActor (MediaItem) async -> [Rating]) async {
        let id = reel.item.id
        guard ratingsByTitle[id] == nil, ratingsLoading.insert(id).inserted else { return }
        defer { ratingsLoading.remove(id) }
        ratingsByTitle[id] = await load(reel.item)
    }

    /// Looks the clip up again after it failed (the "Try Again" button).
    func retry(_ reel: Reel) async {
        failed.remove(reel.clipKey)
        assets[reel.clipKey] = nil
        YouTubePlayback.invalidate(reel.clipKey)
        await resolve(reel, foreground: true)
    }

    private func resolve(_ reel: Reel, foreground: Bool) async {
        guard assets[reel.clipKey] == nil, !failed.contains(reel.clipKey), resolving.insert(reel.clipKey).inserted else { return }
        defer { resolving.remove(reel.clipKey) }
        // One file with sound (HLS or muxed MP4), what the original app plays on iOS: it pages
        // smoothly and starts at once. Else IMDb's trailer file.
        if let muxed = await YouTubePlayback.source(videoID: reel.clipKey, purpose: .clip, foreground: foreground)?.muxed {
            assets[reel.clipKey] = AVURLAsset(url: muxed)
        } else if let imdb = reel.item.imdbID, let stream = await IMDbTrailer.resolve(imdbID: imdb) {
            assets[reel.clipKey] = AVURLAsset(url: stream.url)
        } else {
            failed.insert(reel.clipKey)
        }
    }
}

/// A vertical, swipeable feed: clips start on arrival, tap to pause, jump to the title from any clip.
struct ReelsView: View {
    @Environment(AppModel.self) private var model
    @State private var feed = ReelsFeed()
    /// The clip playing, set once scrolling stops.
    @State private var current: String?
    /// The page the scroll view is on, which moves during a swipe.
    @State private var visible: String?
    @State private var scrolling = false

    var body: some View {
        // Pages are sized to the whole screen, safe areas included, and the scroll view adds no
        // insets of its own, so every page snaps to the same place and its controls sit where the
        // safe area says, clear of the toolbar and the tab bar.
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let page = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(feed.reels) { reel in
                        ReelPage(feed: feed, reel: reel, isCurrent: current == reel.id, insets: insets)
                            .frame(width: page.width, height: page.height)
                            .id(reel.id)
                            .onAppear {
                                if reel.id == feed.reels.suffix(4).first?.id { Task { await feed.loadMore(tmdb: model.tmdb) } }
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(0, for: .scrollContent)
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $visible)
            // The page on screen only changes once the swipe has settled: starting players and
            // lookups mid-swipe used to stall the snap halfway between two clips.
            .onScrollPhaseChange { _, phase in
                scrolling = phase != .idle
                if !scrolling, current != visible { current = visible }
            }
            .onChange(of: visible) { _, now in
                if !scrolling, current != now { current = now }
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea()
        }
        .background(.black)
        .overlay {
            if feed.reels.isEmpty {
                if let message = feed.message {
                    ContentUnavailableView("Clips", systemImage: "play.rectangle.on.rectangle", description: Text(message))
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle("Clips")
        .toolbar(removing: .title)
        .task { if feed.reels.isEmpty { await feed.loadMore(tmdb: model.tmdb) } }
        .task(id: current) {
            if current == nil, let first = feed.reels.first { current = first.id; visible = first.id }
            if let reel = feed.reels.first(where: { $0.id == current }) {
                let model = model
                await feed.prepare(around: reel) { await model.ratings(for: $0) }
            }
        }
        .onChange(of: feed.reels.count) { _, _ in
            if current == nil, let first = feed.reels.first { current = first.id; visible = first.id }
        }
    }
}

private struct ReelPage: View {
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
