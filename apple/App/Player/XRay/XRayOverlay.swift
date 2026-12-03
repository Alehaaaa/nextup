import SwiftUI
import NextupKit

/// Prime Video-style X-Ray over the player: who is in the current scene, with their character.
/// For episodes there is no scene data, so pausing shows the episode's cast (regulars and guest
/// stars from TMDB) instead.
///
/// It is an add-on to the player through `PlayerOverlays`; the player knows nothing about it. Data
/// comes from `XRayClient` (Amazon US X-Ray for 3,265 movies, matched by IMDb id). The file's
/// subtitles, as they appear on screen, line X-Ray up with this exact release (see `XRaySync`);
/// before enough lines have shown, or with subtitles off, timing is guessed from the file's length.
enum XRayFeature {
    @MainActor
    static func register(model: AppModel) {
        PlayerOverlays.register(id: "xray") { context in
            AnyView(XRayOverlay(context: context, model: model))
        }
    }
}

@MainActor
@Observable
final class XRayController {
    private(set) var title: XRayTitle?
    private(set) var timing: XRaySync.Timing = .identity
    private(set) var photos: [String: URL] = [:]
    /// Everyone credited in the episode, for shows.
    private(set) var episodeCast: [XRayTitle.Person] = []
    /// True when `title` came from the viewer's live Amazon X-Ray rather than the dataset.
    private(set) var live = false
    /// Live Amazon X-Ray loaded alongside a dataset title, just for its music and trivia (the dataset
    /// has neither). People and sync stay on `title`; same Amazon US timeline, so `timing` applies to both.
    @ObservationIgnored private var extras: XRayTitle?
    @ObservationIgnored private var collector = XRayCueCollector()
    @ObservationIgnored private var fitting = false
    @ObservationIgnored private var estimatedFor: Double = 0

    func load(_ request: PlaybackRequest, model: AppModel) async {
        title = nil
        timing = .identity
        photos = [:]
        episodeCast = []
        live = false
        extras = nil
        collector.reset()
        estimatedFor = 0
        if request.item.kind == .series {
            await loadEpisodeCast(request, model: model)
            await loadAmazonLive(request, model: model)  // live per-scene X-Ray on top, if signed in
            return
        }
        guard request.item.kind == .movie, let imdb = request.item.imdbID else { return }
        if let found = await XRayClient.shared.title(imdbID: imdb) {
            title = found
            Log.info("X-Ray for \(imdb): \(found.scenes.count) scenes, \(found.cast.count) people", "xray")
            await loadPhotos(found, request: request, model: model)
            await loadAmazonExtras(request, model: model)  // music/trivia on top, if signed in
        } else {
            await loadAmazonLive(request, model: model)  // not in the dataset: try the account's live X-Ray
        }
    }

    /// Pull just the music and trivia from the viewer's live Amazon X-Ray for a dataset movie, which
    /// carries neither. The dataset's scenes, cast and subtitle sync are kept.
    private func loadAmazonExtras(_ request: PlaybackRequest, model: AppModel) async {
        guard model.preferences.showXRay, AmazonXRayClient.shared.isSignedIn(model.secrets),
              let dataset = title else { return }
        let live = await AmazonXRayClient.shared.liveTitle(imdbID: request.item.imdbID, asin: dataset.asin,
                                                           title: request.item.title, year: request.item.year)
        guard let live, live.hasExtras else { return }
        extras = live
        let songCount = live.scenes.reduce(0) { $0 + $1.songs.count }
        Log.info("X-Ray extras from Amazon \(live.asin ?? "?"): \(live.trivia.count) trivia, \(songCount) songs", "xray")
    }

    /// Prime Video's own X-Ray from the viewer's Amazon account, for titles the dataset misses.
    /// Replaces the fallback (episode cast) with real per-scene people when Amazon returns them.
    private func loadAmazonLive(_ request: PlaybackRequest, model: AppModel) async {
        guard model.preferences.showXRay, AmazonXRayClient.shared.isSignedIn(model.secrets) else { return }
        let item = request.item
        let live: XRayTitle?
        if item.kind == .series, let season = request.season, let episode = request.episode {
            // Episodes aren't in the dataset; resolve the show, then this episode, on Amazon.
            live = await AmazonXRayClient.shared.liveEpisode(imdbID: item.imdbID, show: item.title,
                                                             season: season, episode: episode)
        } else {
            live = await AmazonXRayClient.shared.liveTitle(imdbID: item.imdbID, asin: title?.asin,
                                                           title: item.title, year: item.year)
        }
        guard let live, !live.scenes.isEmpty else { return }
        title = live
        self.live = true
        Log.info("Amazon X-Ray for \(live.asin ?? "?"): \(live.scenes.count) scenes, \(live.cast.count) people", "xray")
        if photos.isEmpty, request.item.kind == .movie { await loadPhotos(live, request: request, model: model) }
    }

    /// TMDB profile pictures, matched to X-Ray's cast by name.
    private func loadPhotos(_ title: XRayTitle, request: PlaybackRequest, model: AppModel) async {
        let tmdb = model.tmdb
        guard tmdb.isConfigured, let id = request.item.tmdbID ?? title.tmdbID,
              let detail = try? await tmdb.detail(kind: .movie, tmdbID: id) else { return }
        var found: [String: URL] = [:]
        for member in detail.cast {
            if let url = member.profileURL { found[Self.key(member.name)] = url }
        }
        photos = found
    }

    private func loadEpisodeCast(_ request: PlaybackRequest, model: AppModel) async {
        let tmdb = model.tmdb
        guard tmdb.isConfigured, let id = request.item.tmdbID, let season = request.season, let episode = request.episode,
              let cast = try? await tmdb.episodeCast(tmdbID: id, season: season, episode: episode) else { return }
        var found: [String: URL] = [:]
        for member in cast {
            if let url = member.profileURL { found[Self.key(member.name)] = url }
        }
        photos = found
        episodeCast = cast.map { XRayTitle.Person(id: "tmdb:\($0.id)", name: $0.name, character: $0.character.isEmpty ? nil : $0.character) }
    }

    var hasContent: Bool { title != nil || !episodeCast.isEmpty }

    func photo(for person: XRayTitle.Person) -> URL? { photos[Self.key(person.name)] }

    private static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter }
    }

    /// Until subtitles have been fitted, guess from the file's length (catches PAL speed-up).
    func noteDuration(_ duration: Double) {
        guard let title, duration > 0, timing.source == .runtime, abs(duration - estimatedFor) > 1 else { return }
        estimatedFor = duration
        timing = XRaySync.estimate(fileDuration: duration, amazonRuntime: title.runtime)
    }

    func observe(_ cue: SubtitleCue?) {
        guard let cue, let title, !title.cues.isEmpty,
              collector.observe(start: cue.start, end: cue.end, text: cue.text),
              collector.shouldRefit, !fitting else { return }
        collector.markFitted()
        fitting = true
        let reference = title.cues, observed = collector.cues
        Task {
            let fitted = await Task.detached(priority: .utility) {
                XRaySync.sync(reference: reference, file: observed)
            }.value
            fitting = false
            guard let fitted, fitted.isReliable else { return }
            if fitted.segments != timing.segments {
                Log.info("X-Ray synced on \(observed.count) lines: \(Int(fitted.confidence * 100))% match (lift \(String(format: "%.2f", fitted.lift))), rate \(String(format: "%.4f", fitted.segments[0].rate)), \(fitted.segments.count) segment(s)", "xray")
            }
            timing = fitted
        }
    }

    func people(at position: Double, wholeScene: Bool) -> [XRayTitle.Person] {
        guard let title else { return episodeCast }
        let time = timing.amazonTime(position)
        return wholeScene ? title.sceneCast(at: time) : title.people(at: time)
    }

    /// Songs playing in the current scene (from the live title, or the live extras over a dataset title).
    func songs(at position: Double) -> [XRayTitle.Song] {
        let time = timing.amazonTime(position)
        let own = title?.songs(at: time) ?? []
        return own.isEmpty ? (extras?.songs(at: time) ?? []) : own
    }

    /// Trivia for the current moment (from the live title, or the live extras over a dataset title).
    func facts(at position: Double) -> [XRayTitle.Fact] {
        let time = timing.amazonTime(position)
        let own = title?.facts(at: time) ?? []
        return own.isEmpty ? (extras?.facts(at: time) ?? []) : own
    }
}

struct XRayOverlay: View {
    let context: PlayerOverlayContext
    let model: AppModel
    @State private var controller = XRayController()

    private var visible: Bool {
        guard model.preferences.showXRay, controller.hasContent else { return false }
        // Episodes have no scene timing, so their cast waits for a pause.
        return controller.title != nil ? (context.controlsVisible || context.isPaused) : context.isPaused
    }

    var body: some View {
        GeometryReader { geometry in
            let portrait = geometry.size.height > geometry.size.width
            ZStack(alignment: portrait ? .top : .bottomTrailing) {
                Color.clear
                if visible {
                    let people = controller.people(at: context.position, wholeScene: context.isPaused)
                    let songs = controller.songs(at: context.position)
                    let facts = context.isPaused ? controller.facts(at: context.position) : []
                    if !people.isEmpty || !songs.isEmpty || !facts.isEmpty {
                        // Never over the controls. Landscape: bottom-right, above the scrubber, beside the
                        // title block and clear of play/pause. Portrait: between the top bar and play/pause.
                        XRayCard(heading: controller.title == nil ? "In This Episode" : "X-Ray", people: people,
                                 songs: songs, facts: facts, expanded: context.isPaused, controller: controller,
                                 footer: footer, width: portrait ? nil : 250)
                            .padding(.horizontal)
                            .padding(.top, 72)
                            .padding(.bottom, portrait ? geometry.size.height / 2 + 64 : 132)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: portrait ? .top : .bottomTrailing)
                            .transition(.opacity)
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: visible)
        .allowsHitTesting(visible)
        .task(id: context.request.id) { await controller.load(context.request, model: model) }
        .onChange(of: context.subtitleCue) { _, cue in controller.observe(cue) }
        .onChange(of: context.duration, initial: true) { _, duration in controller.noteDuration(duration) }
        .onChange(of: controller.title?.imdbID) { controller.noteDuration(context.duration) }
    }

    private var footer: String {
        if controller.title == nil { return "Cast from TMDB" }
        if controller.live { return "Live from your Amazon X-Ray" }
        return controller.timing.isReliable ? "Timed to this video's subtitles" : "Turn on subtitles for exact timing"
    }
}

private struct XRayCard: View {
    let heading: String
    let people: [XRayTitle.Person]
    let songs: [XRayTitle.Song]
    let facts: [XRayTitle.Fact]
    let expanded: Bool
    let controller: XRayController
    let footer: String
    /// Fixed beside the title block; nil fills the width (portrait).
    let width: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(heading, systemImage: "person.2.wave.2")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            // Scrolls only when the content doesn't fit (an iPhone on its side).
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }.scrollBounceBehavior(.basedOnSize)
            }
            if expanded {
                Text(footer)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: width, alignment: .leading)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(expanded ? people : Array(people.prefix(3))) { person in
                XRayPersonRow(person: person, photo: controller.photo(for: person))
            }
            if !songs.isEmpty {
                XRaySectionHeader("In This Scene", systemImage: "music.note")
                ForEach(songs) { song in
                    XRayLine(title: song.title, subtitle: song.artist, systemImage: "music.note")
                }
            }
            if !facts.isEmpty {
                XRaySectionHeader("Trivia", systemImage: "lightbulb")
                ForEach(facts) { fact in
                    Text(fact.text.readable)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct XRaySectionHeader: View {
    let title: String
    let systemImage: String
    init(_ title: String, systemImage: String) { self.title = title; self.systemImage = systemImage }

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 2)
    }
}

private struct XRayLine: View {
    let title: String
    let subtitle: String?
    let systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.08), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(title.readable).font(.subheadline.weight(.medium)).lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle.readable).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct XRayPersonRow: View {
    let person: XRayTitle.Person
    let photo: URL?

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: photo) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            }
            .frame(width: 44, height: 44)
            .clipShape(.circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name.readable)
                    .font(.headline)
                    .lineLimit(1)
                if let character = person.character {
                    Text(character.readable)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
