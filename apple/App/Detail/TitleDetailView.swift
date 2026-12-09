import SwiftUI
import NextupKit

/// One detail page for every title, whatever catalog it came from. The page's blocks live in
/// extensions beside this file: +Header (artwork, logo, facts, synopsis), +Actions (Play, Watchlist,
/// Download) and +Episodes (downloaded and season rails); CastRail, EpisodeCard and TitleSections
/// hold the pieces that need no page state.
struct TitleDetailView: View {
    // Internal rather than private: the page's extensions in the files beside this one use them.
    @Environment(AppModel.self) var model
    @State var item: MediaItem
    @State var detail: MediaDetail?
    @State var addonEpisodes: [Episode] = []
    @State var season: Int = 1
    @State var episodes: [Episode] = []
    @State var loadingEpisodes = false
    @State var sourceTarget: SourceTarget?
    @State var pendingPlayback: PlaybackRequest?
    @State var downloadMessage: String?
    @Environment(\.play) var play
    @Environment(\.isCompactWidth) var isCompact
    @State var error: String?
    @State var overviewExpanded = false
    @State var collection: CollectionDetail?
    @State var providers: WatchProviders?
    @State var loadingTrailer = false
    @State var trailerMessage: String?
    @State var ratings: [Rating] = []
    @State var findingSource = false
    @State var confirmingDeleteDownload = false
    /// Episode details for downloaded episodes in other seasons, by "S1E2".
    @State var downloadedEpisodeInfo: [String: Episode] = [:]

    init(item: MediaItem) {
        _item = State(initialValue: item)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                actions.padding(.horizontal, Theme.gutter)
                if let downloadMessage {
                    Text(downloadMessage).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).padding(.horizontal, Theme.gutter)
                }
                if item.kind == .series {
                    downloadedSection
                    episodesSection
                }
                if let detail, !(detail.cast.isEmpty && detail.creatorRefs.isEmpty) { CastRail(detail: detail, kind: item.kind) }
                if let collection, collection.parts.count > 1 {
                    PosterRail(title: collection.ref.name, items: collection.parts, seeAll: .collection(collection.ref)) { part in
                        NavigationLink(value: part) { PosterCard(item: part, caption: part.year.map(String.init)) }
                            .buttonStyle(.plain)
                            .contextMenu { TitleContextMenu(item: part) }
                    }
                }
                if let providers, !providers.isEmpty {
                    WhereToWatchSection(providers: providers).padding(.horizontal, Theme.gutter)
                }
                if let detail { AboutTitleSection(item: item, detail: detail).padding(.horizontal, Theme.gutter) }
                if let similar = detail?.similar, !similar.isEmpty {
                    PosterRail(title: "More Like This", items: similar) { other in
                        NavigationLink(value: other) { PosterCard(item: other) }.buttonStyle(.plain)
                            .contextMenu { TitleContextMenu(item: other) }
                    }
                }
            }
            .padding(.bottom, 40)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .ignoresSafeArea(edges: .top)
        .navigationTitle(item.title)
        .inlineTitle()
        #if os(iOS)
        .toolbar(removing: .title)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) { moreMenu }
        }
        .task { await load() }
        // The bookmark also shows titles on Trakt's, Simkl's or MDBList's watchlist.
        .task(id: model.accountsRevision) { await model.refreshRemoteWatchlists() }
        .task(id: downloadedSeasonsKey) { await loadDownloadedEpisodeInfo() }
        .task(id: ratingsKey) { ratings = await model.ratings(for: item) }
        .overlay {
            if loadingTrailer { ProgressView("Loading trailer…").padding().glassEffect(in: .rect(cornerRadius: Theme.corner)) }
        }
        .alert("No Trailer", isPresented: Binding(get: { trailerMessage != nil }, set: { if !$0 { trailerMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(trailerMessage ?? "")
        }
        .sheet(item: $sourceTarget, onDismiss: startPendingPlayback) { target in
            SourcesView(target: target) { pendingPlayback = $0 }
                .environment(model)
        }
    }

    /// Plays the trailer in the app's player (it was looked up when the page opened, so this is instant).
    func playTrailer() {
        guard !loadingTrailer else { return }
        loadingTrailer = true
        Task {
            defer { loadingTrailer = false }
            if let request = await model.trailerRequest(item: item, youTubeKey: detail?.trailerYouTubeKey,
                                                       imdbID: item.imdbID ?? detail?.item.imdbID) {
                play?.callAsFunction(request)
            } else {
                trailerMessage = "The trailer couldn't be loaded right now."
            }
        }
    }

    var moreMenu: some View {
        Menu {
            if let imdb = item.imdbID, let url = URL(string: "https://www.imdb.com/title/\(imdb)/") {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                Link(destination: url) { Label("Open on IMDb", systemImage: "safari") }
            }
            Section {
                Button { sourceTarget = primaryTarget } label: { Label("Choose Source…", systemImage: "list.bullet") }
                if item.kind == .series {
                    Button { playRandom() } label: { Label("Play Random Episode", systemImage: "dice") }
                        .disabled(episodes.isEmpty)
                    AutoDownloadPicker(item: item)
                }
                Button { model.toggleFavorite(item) } label: {
                    model.isFavorite(item)
                        ? Label("Remove from Favorites", systemImage: "heart.slash")
                        : Label("Add to Favorites", systemImage: "heart")
                }
                if item.kind == .movie {
                    if model.isMovieWatched(item) {
                        Button { model.setWatched(false, item: item) } label: { Label("Mark as Unwatched", systemImage: "eye.slash") }
                    } else {
                        Button { model.markWatched(item) } label: { Label("Mark as Watched", systemImage: "checkmark.circle") }
                    }
                }
                if detail?.trailerYouTubeKey != nil || item.imdbID != nil {
                    Button { playTrailer() } label: { Label("Watch Trailer", systemImage: "film") }
                        .disabled(loadingTrailer)
                }
            }
            if resumeEntry != nil {
                Button(role: .destructive) { model.removeFromContinueWatching(item.id) } label: {
                    Label("Remove from Continue Watching", systemImage: "xmark.circle")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    var resumeEntry: WatchProgress? {
        model.continueWatching().first { $0.id == item.id }
    }

    /// The episode Play starts: this device's Continue Watching, or the one after the furthest
    /// episode in the watched history (Trakt included), whichever is further along.
    var nextUp: (season: Int, episode: Int, resume: Bool)? {
        guard item.kind == .series else { return nil }
        var local: (season: Int, episode: Int, resume: Bool)?
        if let entry = resumeEntry, let s = entry.season, let e = entry.episode {
            local = entry.isFinished ? (s, e + 1, false) : (s, e, true)
        }
        guard let history = model.historyNextEpisode(of: item, seasons: detail?.seasons ?? []) else { return local }
        guard let local else { return (history.season, history.episode, false) }
        return (history.season, history.episode) > (local.season, local.episode) ? (history.season, history.episode, false) : local
    }

    /// Changes when the title's IMDb id or the rating settings change, to reload the chips.
    var ratingsKey: String {
        let p = model.preferences
        return "\(item.imdbID ?? item.id)|\(p.ratingOrderFull.map(\.rawValue))|\(p.hiddenRatings.map(\.rawValue).sorted())|\(model.accountsRevision)"
    }

    var seasonNumbers: [Int] {
        if let seasons = detail?.seasons, !seasons.isEmpty { return seasons.map(\.number) }
        return Array(Set(addonEpisodes.map(\.season))).sorted()
    }

    /// The player opens after the sources sheet has gone, so two presentations never overlap.
    func startPendingPlayback() {
        guard let request = pendingPlayback else { return }
        pendingPlayback = nil
        play?.callAsFunction(request)
    }

    // MARK: Loading

    func load() async {
        error = nil
        let tmdb = model.tmdb
        do {
            if tmdb.isConfigured {
                if item.tmdbID == nil, let imdb = item.imdbID, let found = try await tmdb.find(imdbID: imdb) {
                    item.tmdbID = found.tmdbID
                    if item.backdropURL == nil { item.backdropURL = found.backdropURL }
                }
                if let id = item.tmdbID {
                    let loaded = try await tmdb.detail(kind: item.kind, tmdbID: id)
                    detail = loaded
                    // Look the trailer up now, so Watch Trailer starts at once.
                    if let key = loaded.trailerYouTubeKey { YouTubePlayback.prefetch(key) }
                    if let ref = loaded.collection {
                        collection = try? await tmdb.collection(id: ref.id)
                    }
                    providers = try? await tmdb.watchProviders(kind: item.kind, tmdbID: id,
                                                               region: Locale.current.region?.identifier ?? "US")
                    let keepIMDb = item.imdbID
                    item = loaded.item
                    if item.imdbID == nil { item.imdbID = keepIMDb }
                }
            }
            if item.kind == .series, detail?.seasons.isEmpty ?? true, let imdb = item.imdbID {
                let meta = try await model.addonClient.meta(from: model.addons, type: "series", id: imdb)
                addonEpisodes = meta?.episodes ?? []
            }
        } catch {
            self.error = error.localizedDescription
        }
        if item.kind == .series {
            if let resume = nextUp?.season, seasonNumbers.contains(resume) { season = resume }
            else if let first = seasonNumbers.first { season = first }
            await loadEpisodes()
        }
        // Ask the addons now, so Play and the sources sheet open with their answers ready.
        model.prefetchStreams(for: primaryTarget)
        // A show that keeps its next episodes: queue any that became due.
        if item.kind == .series { Task { await model.topUpAutoDownloads(for: item) } }
    }
}
