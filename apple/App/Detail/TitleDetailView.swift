import SwiftUI
import NextupKit

/// One detail page for every title, whatever catalog it came from.
struct TitleDetailView: View {
    @Environment(AppModel.self) private var model
    @State private var item: MediaItem
    @State private var detail: MediaDetail?
    @State private var addonEpisodes: [Episode] = []
    @State private var season: Int = 1
    @State private var episodes: [Episode] = []
    @State private var loadingEpisodes = false
    @State private var sourceTarget: SourceTarget?
    @State private var pendingPlayback: PlaybackRequest?
    @State private var downloadMessage: String?
    @Environment(\.play) private var play
    @Environment(\.openURL) private var openURL
    @Environment(\.isCompactWidth) private var isCompact
    @State private var error: String?
    @State private var overviewExpanded = false
    @State private var collection: CollectionDetail?
    @State private var providers: WatchProviders?
    @State private var loadingTrailer = false
    @State private var trailerMessage: String?
    @State private var ratings: [Rating] = []
    @State private var findingSource = false
    /// Episode details for downloaded episodes in other seasons, by "S1E2".
    @State private var downloadedEpisodeInfo: [String: Episode] = [:]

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
                if let detail, !(detail.cast.isEmpty && detail.creatorRefs.isEmpty) { castRail(detail) }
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
    private func playTrailer() {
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

    // MARK: Sections

    private var headerHeight: CGFloat { isCompact ? 560 : 520 }

    /// Full-bleed artwork under the glass toolbar; title, facts and synopsis centered over it.
    private var header: some View {
        ZStack(alignment: .bottom) {
            ArtworkImage(url: item.backdropURL ?? item.posterURL)
                .frame(maxWidth: .infinity)
                .frame(height: headerHeight)
                .clipped()
                // Artwork to the screen edges in landscape, not mirrored blur beside it.
                .ignoresSafeArea(edges: .horizontal)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.3),
                .init(color: Theme.background.opacity(0.7), location: 0.72),
                .init(color: Theme.background, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: .horizontal)
            VStack(spacing: 10) {
                TitleLogo(title: item.title, logoURL: detail?.logoURL, compact: isCompact)
                if let tagline = detail?.tagline, !tagline.isEmpty {
                    Text(tagline)
                        .font(.subheadline.italic())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if !facts.isEmpty || detail?.certification != nil {
                    HStack(spacing: 8) {
                        if let rating = detail?.certification {
                            Text(rating)
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary, lineWidth: 1))
                        }
                        Text(facts).font(.subheadline.weight(.medium))
                    }
                }
                if !ratings.isEmpty { RatingsRow(ratings: ratings) }
                if let genres = detail?.genres, !genres.isEmpty {
                    Text(genres.prefix(3).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !item.overview.isEmpty {
                    Text(item.overview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(overviewExpanded ? nil : 3)
                        .frame(maxWidth: 720)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { withAnimation(.smooth) { overviewExpanded.toggle() } }
                        .accessibilityHint("Shows the whole synopsis")
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity)
    }

    private var moreMenu: some View {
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

    private var facts: String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        if item.kind == .series, let seasons = detail?.seasons.count, seasons > 0 {
            parts.append(seasons == 1 ? "1 Season" : "\(seasons) Seasons")
        } else if let runtime = Format.runtime(detail?.runtimeMinutes) {
            parts.append(runtime)
        }
        if ratings.isEmpty, let rating = item.rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        if item.kind == .series, let status = detail?.status, status == "Ended" || status == "Canceled" { parts.append(status) }
        return parts.joined(separator: " · ")
    }

    private var resumeEntry: WatchProgress? {
        model.continueWatching().first { $0.id == item.id }
    }

    /// System glass buttons: a prominent Resume, then Random / Favorite / Watchlist
    /// (round icon buttons on iPhone, labelled buttons on iPad and Mac).
    private var actions: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                Button { playPrimary() } label: {
                    Label {
                        Text(primaryLabel.title) + Text(primaryLabel.code.map { "  \($0)" } ?? "").foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "play.fill")
                    }
                    .lineLimit(1)
                    .frame(maxWidth: isCompact ? .infinity : nil)
                }
                .buttonStyle(.glassProminent)
                .layoutPriority(1)
                .disabled(item.imdbID == nil)

                // Only Watchlist and Download sit beside Play; Random, Favorite and the trailer
                // live in the ⋯ menu so the main button keeps its room.
                actionButton("Watchlist", symbol: model.isOnWatchlist(item) ? "bookmark.fill" : "bookmark") {
                    model.toggleWatchlist(item)
                }
                downloadButton
            }
            .controlSize(isCompact ? .extraLarge : .regular)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var movieDownload: DownloadRecord? { model.downloads.record(for: item.id) }

    /// This show's episodes still arriving.
    private var activeEpisodeDownloads: [DownloadRecord] {
        model.downloads.downloadedEpisodes(of: item).filter { $0.state != .finished }
    }

    @ViewBuilder
    private var downloadButton: some View {
        if item.kind == .movie {
            switch movieDownload?.state {
            case .finished?:
                actionButton("Downloaded", symbol: "checkmark.circle.fill") {}
                    .disabled(true)
            case nil:
                actionButton("Download", symbol: "arrow.down.circle") { download(SourceTarget(item: item, intent: .download)) }
            case let state?:
                // A ring fills around the icon as the file arrives; tap pauses or resumes.
                let record = movieDownload!
                dialButton(fraction: record.fraction, running: state == .downloading || state == .queued) {
                    if state == .downloading || state == .queued { model.downloads.pause(record.id) } else { model.downloads.resume(record.id) }
                }
            }
        } else if !activeEpisodeDownloads.isEmpty {
            let active = activeEpisodeDownloads
            let running = active.contains { $0.state == .downloading || $0.state == .queued }
            dialButton(fraction: active.count == 1 ? active[0].fraction : active.combinedFraction, running: running) {
                for record in active {
                    if running { if record.state == .downloading || record.state == .queued { model.downloads.pause(record.id) } }
                    else { model.downloads.resume(record.id) }
                }
            }
        } else {
            actionButton(seriesDownloadTitle, symbol: "arrow.down.circle") { downloadSeries() }
                .disabled(episodes.isEmpty)
        }
    }

    /// The download button while something downloads: the icon becomes a filling ring.
    @ViewBuilder
    private func dialButton(fraction: Double, running: Bool, action: @escaping () -> Void) -> some View {
        let percent = "\(Int((fraction * 100).rounded(.down)))%"
        let label = Label {
            Text(running ? "Downloading \(percent)" : "Paused \(percent)").monospacedDigit()
        } icon: {
            DownloadDial(fraction: fraction, paused: !running)
        }
        Group {
            if isCompact {
                Button(action: action) { label }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            } else {
                Button(action: action) { label }
                    .buttonStyle(.glass)
            }
        }
        .accessibilityLabel(running ? "Pause download, \(percent)" : "Resume download, \(percent)")
    }

    private var seriesDownloadTitle: String {
        switch model.preferences.seriesDownload {
        case .episode: return "Download Episode"
        case .next: return "Download Next \(model.preferences.nextEpisodeCount)"
        case .season: return "Download Season \(season)"
        }
    }

    /// The Download setting: open the sources sheet, or take the best source straight away.
    private func download(_ target: SourceTarget) {
        var target = target
        target.intent = .download
        guard model.preferences.downloadMode == .automatic else {
            sourceTarget = target
            return
        }
        let label = target.season.flatMap { s in target.episode.map { String(format: "S%02dE%02d", s, $0) } } ?? item.title
        downloadMessage = "Finding the best source for \(label)…"
        Task {
            let ok = await model.downloadAutomatically(target)
            downloadMessage = ok ? "Downloading \(label)." : "No source for \(label) could be opened. Try choosing one."
        }
    }

    /// The episode Play would start: where Continue Watching is, else the first one shown.
    private var currentEpisode: Episode? {
        if let entry = resumeEntry, let s = entry.season, let e = entry.episode {
            let number = entry.isFinished ? e + 1 : e
            if let match = episodes.first(where: { $0.season == s && $0.number == number }) { return match }
            if s == season { return nil }
        }
        return episodes.first
    }

    /// One episode, the next few, or the whole season, as set in Settings → Downloads.
    private func downloadSeries() {
        let item = self.item
        switch model.preferences.seriesDownload {
        case .episode:
            guard let episode = currentEpisode ?? episodes.first else { return }
            download(SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title))
        case .next:
            guard let first = currentEpisode ?? episodes.first else { return }
            let count = model.preferences.nextEpisodeCount
            downloadMessage = "Finding sources for \(count) episodes…"
            Task {
                var list = [first]
                while list.count < count, let last = list.last,
                      let next = await model.nextEpisode(after: item, season: last.season, episode: last.number) {
                    list.append(next)
                }
                let started = await model.downloadEpisodes(item: item, episodes: list)
                downloadMessage = started == 0 ? "No episodes could be queued." : "Downloading \(started) of \(list.count) episodes."
            }
        case .season:
            let list = episodes
            downloadMessage = "Finding sources for \(list.count) episodes…"
            Task {
                let started = await model.downloadEpisodes(item: item, episodes: list)
                downloadMessage = started == 0 ? "No episodes could be queued." : "Downloading \(started) of \(list.count) episodes."
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        if isCompact {
            Button(action: action) { Label(title, systemImage: symbol) }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        } else {
            Button(action: action) { Label(title, systemImage: symbol) }
                .buttonStyle(.glass)
        }
    }

    private func playRandom() {
        guard let episode = episodes.randomElement() else { return }
        openSources(for: episode)
    }

    private var primaryLabel: (title: String, code: String?) {
        guard let entry = resumeEntry else {
            return item.kind == .series ? ("Play", "S01E01") : ("Play", nil)
        }
        if let s = entry.season, let e = entry.episode {
            return entry.isFinished ? ("Next", String(format: "S%02dE%02d", s, e + 1)) : ("Resume", String(format: "S%02dE%02d", s, e))
        }
        return ("Resume", nil)
    }

    private func playPrimary() { open(primaryTarget) }

    /// What Play opens: the movie, or the episode to resume or start with.
    private var primaryTarget: SourceTarget {
        guard item.kind == .series else { return SourceTarget(item: item) }
        if let entry = resumeEntry, let s = entry.season, let e = entry.episode {
            let next = entry.isFinished ? e + 1 : e
            let title = episodes.first { $0.season == s && $0.number == next }?.title
            return SourceTarget(item: item, season: s, episode: next, episodeTitle: title)
        }
        let first = episodes.first
        return SourceTarget(item: item, season: first?.season ?? 1, episode: first?.number ?? 1, episodeTitle: first?.title)
    }

    /// Downloaded files play straight away, offline; everything else goes through the sources
    /// sheet, or straight to the best source when Play is set to pick one.
    private func open(_ target: SourceTarget) {
        let key = target.season.flatMap { s in target.episode.map { "\(item.id):\(s):\($0)" } } ?? item.id
        if target.intent == .play, let local = model.downloads.localURL(for: key) {
            play?.callAsFunction(PlaybackRequest(url: local, item: item, season: target.season, episode: target.episode,
                                                 episodeTitle: target.episodeTitle, sourceLabel: "Downloaded"))
        } else if target.intent == .play, model.preferences.playMode == .automatic {
            playBest(target)
        } else {
            sourceTarget = target
        }
    }

    /// Play set to Play Best Source: the first source that passes the filters and opens. When none
    /// does, the sources sheet opens so the user can pick.
    private func playBest(_ target: SourceTarget) {
        guard !findingSource else { return }
        findingSource = true
        downloadMessage = "Finding the best source…"
        Task {
            defer { findingSource = false }
            do {
                let resolved = try await model.autoResolve(target)
                downloadMessage = nil
                play?.callAsFunction(PlaybackRequest(url: resolved.url, item: item, season: target.season, episode: target.episode,
                                                     episodeTitle: target.episodeTitle, sourceLabel: resolved.filename))
            } catch {
                downloadMessage = "No source opened by itself. Pick one below."
                sourceTarget = target
            }
        }
    }

    /// Changes when the title's IMDb id or the rating settings change, to reload the chips.
    private var ratingsKey: String {
        let p = model.preferences
        return "\(item.imdbID ?? item.id)|\(p.ratingOrderFull.map(\.rawValue))|\(p.hiddenRatings.map(\.rawValue).sorted())|\(model.accountsRevision)"
    }

    private var seasonNumbers: [Int] {
        if let seasons = detail?.seasons, !seasons.isEmpty { return seasons.map(\.number) }
        return Array(Set(addonEpisodes.map(\.season))).sorted()
    }

    private func downloadRecord(for episode: Episode) -> DownloadRecord? {
        model.downloads.record(for: "\(item.id):\(episode.season):\(episode.number)")
    }

    /// Every episode of this show on the device or on its way, in order.
    private var downloadedEpisodes: [DownloadRecord] {
        model.downloads.downloadedEpisodes(of: item)
            .sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
    }

    private var downloadedSeasonsKey: [Int] {
        Array(Set(downloadedEpisodes.compactMap(\.season))).sorted()
    }

    /// Stills and synopses for the downloaded episodes (from the cache when offline).
    private func loadDownloadedEpisodeInfo() async {
        for season in downloadedSeasonsKey where !downloadedEpisodeInfo.keys.contains(where: { $0.hasPrefix("S\(season)E") }) {
            for episode in await model.episodes(of: item, season: season) ?? [] {
                downloadedEpisodeInfo[episode.id] = episode
            }
        }
    }

    private func episode(for record: DownloadRecord) -> Episode {
        let season = record.season ?? 1, number = record.episode ?? 1
        if let known = downloadedEpisodeInfo["S\(season)E\(number)"] ?? episodes.first(where: { $0.season == season && $0.number == number }) {
            return known
        }
        return Episode(season: season, number: number, title: record.episodeTitle ?? "Episode \(number)")
    }

    /// The show's episodes on this device, above the season rail; they play offline.
    @ViewBuilder
    private var downloadedSection: some View {
        let records = downloadedEpisodes
        let keep = model.downloads.autoDownloadCount(for: item.id)
        if !records.isEmpty || keep > 0 {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Downloaded").font(.headline)
                    Spacer()
                    Menu {
                        AutoDownloadPicker(item: item)
                    } label: {
                        Text(keep > 0 ? "Auto: \(AutoDownloadPicker.title(keep))" : "Auto-Download Off")
                            .font(.subheadline)
                    }
                    .fixedSize()
                }
                .padding(.horizontal, Theme.gutter)
                if records.isEmpty {
                    Text("The next \(keep == 1 ? "episode" : "\(keep) episodes") will download when a source is found.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, Theme.gutter)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(records) { record in
                                let saved = self.episode(for: record)
                                Button { openSources(for: saved) } label: {
                                    EpisodeCard(episode: saved, progress: progress(for: saved), watched: isWatched(saved),
                                                hidesSpoilers: model.hidesSpoilers(item, season: saved.season, episode: saved.number),
                                                width: isCompact ? 220 : 300, download: record, showsSeason: true)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { episodeMenu(saved) }
                            }
                        }
                        .padding(.horizontal, Theme.gutter)
                        .scrollTargetLayout()
                    }
                    .scrollClipDisabled()
                    .scrollTargetBehavior(.viewAligned)
                }
            }
        }
    }

    /// Season menu, then an episode rail (the same on iPhone, iPad and Mac).
    @ViewBuilder
    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            seasonMenu.padding(.horizontal, Theme.gutter)

            if loadingEpisodes {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(episodes) { episode in
                            Button { openSources(for: episode) } label: {
                                EpisodeCard(episode: episode, progress: progress(for: episode), watched: isWatched(episode),
                                            hidesSpoilers: model.hidesSpoilers(item, season: episode.season, episode: episode.number),
                                            width: isCompact ? 260 : 340, download: downloadRecord(for: episode))
                            }
                            .buttonStyle(.plain)
                            .contextMenu { episodeMenu(episode) }
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                    .scrollTargetLayout()
                }
                .scrollClipDisabled()
                .scrollTargetBehavior(.viewAligned)
            }
        }
        .task(id: season) { await loadEpisodes() }
    }

    @ViewBuilder
    private var seasonMenu: some View {
        if seasonNumbers.count > 1 {
            Picker("Season", selection: $season) {
                ForEach(seasonNumbers, id: \.self) { Text("Season \($0)").tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        } else {
            Text("Season \(season)").font(.headline)
        }
    }

    @ViewBuilder
    private func episodeMenu(_ episode: Episode) -> some View {
        Button { openSources(for: episode) } label: { Label("Play", systemImage: "play") }
        if model.preferences.playMode == .automatic {
            Button {
                sourceTarget = SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title)
            } label: { Label("Choose Source…", systemImage: "list.bullet") }
        }
        if let record = downloadRecord(for: episode) {
            switch record.state {
            case .finished:
                Button {} label: { Label("Downloaded", systemImage: "arrow.down.circle.fill") }
                    .disabled(true)
            case .downloading, .queued:
                Button { model.downloads.pause(record.id) } label: { Label("Pause Download", systemImage: "pause") }
            case .paused, .failed:
                Button { model.downloads.resume(record.id) } label: {
                    Label(record.state == .failed ? "Retry Download" : "Resume Download", systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) { model.downloads.delete(record.id) } label: {
                Label(record.state == .finished ? "Delete Download" : "Cancel Download", systemImage: "trash")
            }
        } else {
            Button {
                download(SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title))
            } label: { Label("Download", systemImage: "arrow.down.circle") }
            Button { openSources(for: episode, intent: .download) } label: { Label("Download From…", systemImage: "list.bullet") }
        }
        Button { model.markWatched(item, season: episode.season, episode: episode.number) } label: {
            Label("Mark as Watched", systemImage: "checkmark.circle")
        }
    }

    private func openSources(for episode: Episode, intent: SourceIntent = .play) {
        open(SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title, intent: intent))
    }

    /// Finished, or before the episode Continue Watching is on.
    private func isWatched(_ episode: Episode) -> Bool {
        model.isEpisodeWatched(item, season: episode.season, episode: episode.number)
    }

    private func progress(for episode: Episode) -> Double? {
        let key = "\(item.id):\(episode.season):\(episode.number)"
        guard let position = model.progress.position(for: key), let runtime = episode.runtimeMinutes, runtime > 0 else { return nil }
        return min(1, position / Double(runtime * 60))
    }

    /// Directors or creators, then the cast. Each opens the person's page with their credits.
    /// Crew first (directors or creators), then the top-billed stars a little larger, then the
    /// rest of the cast, each group under its own small heading with a rule between them.
    private func castRail(_ detail: MediaDetail) -> some View {
        var seen = Set<String>()
        let crew = detail.creatorRefs.filter { seen.insert("\($0.id)-\($0.role ?? "")").inserted }
        let cast = detail.cast.map {
            TMDBRef(id: $0.id, name: $0.name, imageURL: $0.profileURL, role: $0.character)
        }.filter { seen.insert("\($0.id)-\($0.role ?? "")").inserted }
        let starCount = min(cast.count, 4)
        let groups: [CastGroup] = [
            CastGroup(title: item.kind == .movie ? (crew.count > 1 ? "Directors" : "Director") : "Created By", people: crew, size: 72),
            CastGroup(title: "Starring", people: Array(cast.prefix(starCount)), size: 84),
            CastGroup(title: "Cast", people: Array(cast.dropFirst(starCount)), size: 64),
        ].filter { !$0.people.isEmpty }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Cast & Crew").font(.title3.weight(.bold)).padding(.horizontal, Theme.gutter)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 18) {
                    ForEach(Array(groups.enumerated()), id: \.element.title) { index, group in
                        if index > 0 {
                            Divider().frame(height: 96).padding(.top, 26)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(group.people, id: \.self) { person in
                                    personCard(person, size: group.size)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.gutter)
            }
            .scrollClipDisabled()
        }
    }

    private struct CastGroup {
        let title: String
        let people: [TMDBRef]
        let size: CGFloat
    }

    private func personCard(_ person: TMDBRef, size: CGFloat) -> some View {
        NavigationLink(value: BrowseSource.person(TMDBRef(id: person.id, name: person.name, imageURL: person.imageURL))) {
            VStack(spacing: 6) {
                ArtworkImage(url: person.imageURL)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay {
                        if person.imageURL == nil {
                            Image(systemName: "person.fill").font(.title2).foregroundStyle(.secondary)
                        }
                    }
                Text(person.name).font(.caption.weight(.medium)).lineLimit(1)
                Text(person.role ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: size + 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The player opens after the sources sheet has gone, so two presentations never overlap.
    private func startPendingPlayback() {
        guard let request = pendingPlayback else { return }
        pendingPlayback = nil
        play?.callAsFunction(request)
    }

    // MARK: Loading

    private func load() async {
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
            if let resume = resumeEntry?.season, seasonNumbers.contains(resume) { season = resume }
            else if let first = seasonNumbers.first { season = first }
            await loadEpisodes()
        }
        // Ask the addons now, so Play and the sources sheet open with their answers ready.
        model.prefetchStreams(for: primaryTarget)
        // A show that keeps its next episodes: queue any that became due.
        if item.kind == .series { Task { await model.topUpAutoDownloads(for: item) } }
    }

    private func loadEpisodes() async {
        if detail?.seasons.isEmpty ?? true {
            episodes = addonEpisodes.filter { $0.season == season }
            return
        }
        guard let id = item.tmdbID else { return }
        loadingEpisodes = true
        defer { loadingEpisodes = false }
        episodes = (try? await model.tmdb.season(tmdbID: id, number: season)) ?? []
    }
}

/// A landscape card in the episode rail: still with progress, "E1 · Title", air date or runtime, and the synopsis.
private struct EpisodeCard: View {
    let episode: Episode
    var progress: Double?
    var watched: Bool
    /// Hide Spoilers: blur the still, title and synopsis of an episode not watched yet.
    var hidesSpoilers = false
    var width: CGFloat
    var download: DownloadRecord? = nil
    /// "S1 · E2" instead of "E2", for rails that mix seasons.
    var showsSeason = false

    private var isUpcoming: Bool { episode.airDate.map { $0 > Date() } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkImage(url: episode.stillURL)
                .frame(width: width, height: width * 9 / 16)
                .spoilerBlur(hidesSpoilers, radius: 24, opaque: true)
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0, !watched {
                        ProgressView(value: progress)
                            .padding(.horizontal, 10).padding(.bottom, 10)
                    }
                }
                .overlay {
                    if let download, download.state != .finished {
                        DownloadSweep(fraction: download.fraction, status: download.sweepStatus, compact: true)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if download?.state == .finished {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.5))
                            .padding(8)
                            .accessibilityLabel("Downloaded")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if watched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .tint)
                            .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .opacity(isUpcoming ? 0.55 : 1)
            HStack(spacing: 0) {
                Text(showsSeason ? "S\(episode.season) · E\(episode.number)  ·  " : "E\(episode.number)  ·  ").foregroundStyle(.secondary)
                Text(episode.title).fontWeight(.semibold).spoilerBlur(hidesSpoilers)
            }
            .font(.subheadline)
            .lineLimit(1)
            Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if !episode.overview.isEmpty {
                Text(episode.overview)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .spoilerBlur(hidesSpoilers)
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var meta: String {
        var parts: [String] = []
        if let date = episode.airDate {
            parts.append(isUpcoming ? "Airs " + date.formatted(date: .abbreviated, time: .omitted)
                                    : date.formatted(date: .abbreviated, time: .omitted))
        }
        if let runtime = Format.runtime(episode.runtimeMinutes) { parts.append(runtime) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}

/// The title's logo when TMDB has one, else its name in large type.
private struct TitleLogo: View {
    let title: String
    let logoURL: URL?
    let compact: Bool

    var body: some View {
        if let logoURL {
            AsyncImage(url: logoURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    text.opacity(phase.error == nil ? 0 : 1)
                }
            }
            .frame(maxWidth: compact ? 300 : 420, maxHeight: compact ? 120 : 140)
            .accessibilityLabel(title)
        } else {
            text
        }
    }

    private var text: some View {
        Text(title)
            .font(compact ? .largeTitle.bold() : .title.bold())
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .minimumScaleFactor(0.7)
    }
}

/// Tagline, full synopsis and the facts table (director, studio, release, language…).
private struct AboutTitleSection: View {
    let item: MediaItem
    let detail: MediaDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("About").font(.title3.weight(.bold))
            if !detail.genreRefs.isEmpty || !detail.studioRefs.isEmpty {
                // Genres and studios open their own pages, like cast members.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(detail.genreRefs) { genre in
                            NavigationLink(value: BrowseSource.genre(genre, item.kind)) { Text(genre.name) }
                        }
                        ForEach(detail.studioRefs) { studio in
                            NavigationLink(value: BrowseSource.company(studio, item.kind)) {
                                Label(studio.name, systemImage: studio.role == "network" ? "tv" : "building.2")
                            }
                        }
                    }
                }
                .scrollClipDisabled()
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(rows, id: \.0) { row in
                    GridRow {
                        Text(row.0).foregroundStyle(.secondary)
                        Text(row.1)
                    }
                }
            }
            .font(.subheadline)
        }
        .frame(maxWidth: 820, alignment: .leading)
    }

    private var rows: [(String, String)] {
        var rows: [(String, String)] = []
        // Writers have no faces in the rail, so they keep a line here.
        if !detail.writers.isEmpty { rows.append((detail.writers.count > 1 ? "Writers" : "Writer", detail.writers.joined(separator: ", "))) }
        if !detail.genres.isEmpty && detail.genreRefs.isEmpty { rows.append(("Genres", detail.genres.joined(separator: ", "))) }
        if let date = detail.releaseDate {
            rows.append((item.kind == .movie ? "Released" : "First aired", date.formatted(date: .long, time: .omitted)))
        }
        if let status = detail.status { rows.append(("Status", status)) }
        if item.kind == .series, let count = detail.episodeCount, count > 0 { rows.append(("Episodes", "\(count)")) }
        if let runtime = Format.runtime(detail.runtimeMinutes) { rows.append(("Runtime", runtime)) }
        if !detail.studios.isEmpty && detail.studioRefs.isEmpty { rows.append((item.kind == .movie ? "Studio" : "Network", detail.studios.joined(separator: ", "))) }
        if let language = detail.originalLanguage { rows.append(("Language", language)) }
        if let budget = detail.budget { rows.append(("Budget", budget.formatted(.currency(code: "USD").precision(.fractionLength(0))))) }
        if let revenue = detail.revenue { rows.append(("Box office", revenue.formatted(.currency(code: "USD").precision(.fractionLength(0))))) }
        return rows
    }
}

/// Streaming services, free options, rentals and purchases in the user's region (TMDB, data
/// from JustWatch). Each logo opens TMDB's page, which links on to the service.
private struct WhereToWatchSection: View {
    let providers: WatchProviders

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Where to Watch").font(.title3.weight(.bold))
            ForEach(providers.groups) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(group.providers) { provider in
                                logo(provider)
                            }
                        }
                    }
                    .scrollClipDisabled()
                }
            }
            Text("Availability from JustWatch via TMDB.").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: 820, alignment: .leading)
    }

    @ViewBuilder
    private func logo(_ provider: TMDBRef) -> some View {
        let content = VStack(spacing: 6) {
            ArtworkImage(url: provider.imageURL)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text(provider.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 72)
        if let link = providers.link {
            Link(destination: link) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}

/// The title's scores in the user's order, each after its service's own icon (IMDb, the
/// Tomatometer's tomato or splat, the Popcornmeter's bucket, Metacritic in its score colour, ...),
/// all drawn the same size.
struct RatingsRow: View {
    let ratings: [Rating]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips
            ScrollView(.horizontal, showsIndicators: false) { chips }
        }
    }

    private var chips: some View {
        HStack(spacing: 16) {
            ForEach(ratings) { rating in
                HStack(spacing: 6) {
                    RatingIcon(rating: rating)
                    Text(rating.display).font(.subheadline.weight(.bold)).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(rating.source.title): \(rating.display)")
            }
        }
        .fixedSize()
    }
}

/// A rating service's icon at a fixed size. Rotten Tomatoes' icons follow its rules: the fresh
/// tomato or full popcorn at 60% and up, the splat or tipped bucket below, and the Certified Fresh
/// and Verified Hot badges (a little larger, as they carry text) only when Rotten Tomatoes has
/// designated the title. Metacritic follows its own colours: green 61 and up, yellow 40 to 60, red below.
struct RatingIcon: View {
    let source: RatingSource
    var score: Double = 100
    var certified = false
    var size: CGFloat = 18

    init(rating: Rating, size: CGFloat = 18) {
        source = rating.source
        score = rating.score
        certified = rating.certified
        self.size = size
    }

    init(source: RatingSource, size: CGFloat = 18) {
        self.source = source
        self.size = size
    }

    var body: some View {
        let badge = certified && (source == .rottenTomatoes || source == .rottenTomatoesAudience)
        Image(Self.asset(source, score: score, certified: certified))
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: badge ? size * 1.4 : size, height: badge ? size * 1.4 : size)
            .padding(.vertical, badge ? -size * 0.2 : 0)
            .accessibilityHidden(true)
    }

    static func asset(_ source: RatingSource, score: Double, certified: Bool) -> String {
        let fresh = score >= 60
        switch source {
        case .imdb: return "rating-imdb"
        case .rottenTomatoes:
            return certified ? "rating-rt-certified-fresh" : fresh ? "rating-rt-fresh" : "rating-rt-rotten"
        case .rottenTomatoesAudience:
            return certified ? "rating-rt-verified-hot" : fresh ? "rating-rt-hot" : "rating-rt-stale"
        case .metacritic, .metacriticUser:
            return score >= 61 ? "rating-metacritic-good" : score >= 40 ? "rating-metacritic-mixed" : "rating-metacritic-poor"
        case .letterboxd: return "rating-letterboxd"
        case .trakt: return "rating-trakt"
        case .tmdb: return "rating-tmdb"
        }
    }
}
