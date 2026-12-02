import SwiftUI
import NextupKit

/// Prime Video-style X-Ray over the player: who is in the current scene, with their character.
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
    @ObservationIgnored private var collector = XRayCueCollector()
    @ObservationIgnored private var fitting = false
    @ObservationIgnored private var estimatedFor: Double = 0

    func load(_ request: PlaybackRequest, model: AppModel) async {
        title = nil
        timing = .identity
        photos = [:]
        collector.reset()
        estimatedFor = 0
        guard request.item.kind == .movie, let imdb = request.item.imdbID,
              let found = await XRayClient.shared.title(imdbID: imdb) else { return }
        title = found
        Log.info("X-Ray for \(imdb): \(found.scenes.count) scenes, \(found.cast.count) people", "xray")
        await loadPhotos(found, request: request, model: model)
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
        guard let title else { return [] }
        let time = timing.amazonTime(position)
        return wholeScene ? title.sceneCast(at: time) : title.people(at: time)
    }
}

struct XRayOverlay: View {
    let context: PlayerOverlayContext
    let model: AppModel
    @State private var controller = XRayController()

    private var visible: Bool {
        model.preferences.showXRay && controller.title != nil && (context.controlsVisible || context.isPaused)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if visible {
                let people = controller.people(at: context.position, wholeScene: context.isPaused)
                if !people.isEmpty {
                    XRayCard(people: people, expanded: context.isPaused, controller: controller,
                             synced: controller.timing.isReliable)
                        .padding(.leading)
                        .padding(.top, 72)
                        .padding(.bottom, 132)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .transition(.opacity)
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
}

private struct XRayCard: View {
    let people: [XRayTitle.Person]
    let expanded: Bool
    let controller: XRayController
    let synced: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("X-Ray", systemImage: "person.2.wave.2")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            // Scrolls only when the scene's cast doesn't fit (an iPhone on its side).
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }.scrollBounceBehavior(.basedOnSize)
            }
            if expanded {
                Text(synced ? "Timed to this video's subtitles" : "Turn on subtitles for exact timing")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(expanded ? people : Array(people.prefix(3))) { person in
                XRayPersonRow(person: person, photo: controller.photo(for: person))
            }
        }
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
                Text(person.name)
                    .font(.headline)
                    .lineLimit(1)
                if let character = person.character {
                    Text(character)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
