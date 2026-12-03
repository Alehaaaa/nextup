import SwiftUI
import NextupKit

/// What the player shows above the timeline: the title's logo, a short description and a line of facts.
struct PlayerInfo: Equatable {
    var logoURL: URL?
    var title: String
    /// "S01E04 · The Long Night" for an episode.
    var episodeLine: String?
    var overview: String
    var rating: Double?
    var runtimeMinutes: Int?
    var date: String?
    var certification: String?
    var genres: [String] = []

    /// What the request already knows, shown at once while TMDB answers.
    init(request: PlaybackRequest) {
        title = request.item.title
        overview = request.item.overview
        rating = request.item.rating
        date = request.item.year.map(String.init)
        if let season = request.season, let episode = request.episode {
            episodeLine = String(format: "S%02dE%02d", season, episode) + (request.episodeTitle.map { " · \($0)" } ?? "")
        }
    }

    /// Fills in the logo, runtime, certification, genres and, for an episode, its own description and air date.
    static func load(_ request: PlaybackRequest, tmdb: TMDBClient) async -> PlayerInfo {
        var info = PlayerInfo(request: request)
        guard let tmdbID = request.item.tmdbID, tmdb.isConfigured else { return info }
        async let detailTask = try? tmdb.detail(kind: request.item.kind, tmdbID: tmdbID)
        async let episodesTask = episodes(request, tmdbID: tmdbID, tmdb: tmdb)
        if let detail = await detailTask {
            info.logoURL = detail.logoURL
            info.runtimeMinutes = detail.runtimeMinutes
            info.certification = detail.certification
            info.genres = Array(detail.genres.prefix(2))
            if info.overview.isEmpty { info.overview = detail.item.overview }
            if info.rating == nil { info.rating = detail.item.rating }
            if let released = detail.releaseDate { info.date = Self.year(released) }
        }
        if let episodes = await episodesTask, let number = request.episode,
           let episode = episodes.first(where: { $0.number == number }) {
            info.episodeLine = "\(episode.code) · \(episode.title)"
            if !episode.overview.isEmpty { info.overview = episode.overview }
            if let minutes = episode.runtimeMinutes { info.runtimeMinutes = minutes }
            if let aired = episode.airDate { info.date = aired.formatted(date: .abbreviated, time: .omitted) }
        }
        return info
    }

    private static func episodes(_ request: PlaybackRequest, tmdbID: Int, tmdb: TMDBClient) async -> [Episode]? {
        guard let season = request.season else { return nil }
        return try? await tmdb.season(tmdbID: tmdbID, number: season)
    }

    private static func year(_ date: Date) -> String { String(Calendar.current.component(.year, from: date)) }

    /// "★ 7.4 · 1h 52m · 2024 · PG-13 · Crime, Drama".
    var facts: [String] {
        var out: [String] = []
        if let rating, rating > 0 { out.append("★ " + rating.formatted(.number.precision(.fractionLength(1)))) }
        if let runtimeMinutes, runtimeMinutes > 0 {
            out.append(runtimeMinutes >= 60 ? "\(runtimeMinutes / 60)h \(runtimeMinutes % 60)m" : "\(runtimeMinutes)m")
        }
        if let date { out.append(date) }
        if let certification, !certification.isEmpty { out.append(certification) }
        if !genres.isEmpty { out.append(genres.joined(separator: ", ")) }
        return out
    }
}

/// The details block at the bottom left of the player, over the timeline. X-Ray takes the right side.
struct PlayerInfoBlock: View {
    let info: PlayerInfo
    let compact: Bool
    /// An iPhone on its side: no description and a narrower block, so it stays clear of play/pause.
    var short = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            logo
            if let line = info.episodeLine {
                Text(line).font(compact ? .subheadline : .headline).lineLimit(1)
            }
            if !info.facts.isEmpty {
                Text(info.facts.joined(separator: "  ·  "))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            if !info.overview.isEmpty, !short {
                Text(info.overview.readable)
                    .font(compact ? .caption : .subheadline)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(compact ? 2 : 3)
            }
        }
        .frame(maxWidth: short ? 280 : 440, alignment: .leading)
        .shadow(color: .black.opacity(0.6), radius: 6)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var logo: some View {
        let title = Text(info.title).font(compact ? .title3 : .title2).bold().lineLimit(2)
        if let url = info.logoURL {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                        .frame(maxWidth: compact ? 180 : 260, maxHeight: short ? 40 : compact ? 48 : 72, alignment: .leading)
                        .accessibilityLabel(info.title)
                } else {
                    title
                }
            }
        } else {
            title
        }
    }
}
