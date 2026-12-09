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
