import SwiftUI
import NextupKit

/// Play, Watchlist and Download beside each other, and what each of them starts.
extension TitleDetailView {
    /// System glass buttons: a prominent Resume, then Random / Favorite / Watchlist
    /// (round icon buttons on iPhone, labelled buttons on iPad and Mac).
    var actions: some View {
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

    var movieDownload: DownloadRecord? { model.downloads.record(for: item.id) }

    /// This show's episodes still arriving.
    var activeEpisodeDownloads: [DownloadRecord] {
        model.downloads.downloadedEpisodes(of: item).filter { $0.state != .finished }
    }

    @ViewBuilder
    var downloadButton: some View {
        if item.kind == .movie {
            switch movieDownload?.state {
            case .finished?:
                // Tap to remove the file, after confirming.
                actionButton("Downloaded", symbol: "checkmark.circle.fill") { confirmingDeleteDownload = true }
                    .confirmationDialog("Delete the downloaded copy of \(item.title)?", isPresented: $confirmingDeleteDownload,
                                        titleVisibility: .visible) {
                        Button("Delete Download", role: .destructive) { model.downloads.delete(item.id) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(Format.bytes(movieDownload?.totalBytes).map { "This frees \($0). You can download it again later." }
                             ?? "You can download it again later.")
                    }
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
    func dialButton(fraction: Double, running: Bool, action: @escaping () -> Void) -> some View {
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

    var seriesDownloadTitle: String {
        switch model.preferences.seriesDownload {
        case .episode: return "Download Episode"
        case .next: return "Download Next \(model.preferences.nextEpisodeCount)"
        case .season: return "Download Season \(season)"
        }
    }

    /// The Download setting: open the sources sheet, or take the best source straight away.
    func download(_ target: SourceTarget) {
        var target = target
        target.intent = .download
        guard model.preferences.downloadMode == .automatic else {
            sourceTarget = target
            return
        }
        let label = target.season.flatMap { s in target.episode.map { Episode.formatCode(season: s, episode: $0) } } ?? item.title
        downloadMessage = "Finding the best source for \(label)…"
        Task {
            let ok = await model.downloadAutomatically(target)
            downloadMessage = ok ? "Downloading \(label)." : "No source for \(label) could be opened. Try choosing one."
        }
    }

    /// The episode Play would start: where Continue Watching is, else the first one shown.
    var currentEpisode: Episode? {
        if let entry = resumeEntry, let s = entry.season, let e = entry.episode {
            let number = entry.isFinished ? e + 1 : e
            if let match = episodes.first(where: { $0.season == s && $0.number == number }) { return match }
            if s == season { return nil }
        }
        return episodes.first
    }

    /// One episode, the next few, or the whole season, as set in Settings → Downloads.
    func downloadSeries() {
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
    func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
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

    func playRandom() {
        guard let episode = episodes.randomElement() else { return }
        openSources(for: episode)
    }

    var primaryLabel: (title: String, code: String?) {
        guard let entry = resumeEntry else {
            return item.kind == .series ? ("Play", "S01E01") : ("Play", nil)
        }
        if let s = entry.season, let e = entry.episode {
            return entry.isFinished ? ("Next", Episode.formatCode(season: s, episode: e + 1)) : ("Resume", Episode.formatCode(season: s, episode: e))
        }
        return ("Resume", nil)
    }

    func playPrimary() { open(primaryTarget) }

    /// What Play opens: the movie, or the episode to resume or start with.
    var primaryTarget: SourceTarget {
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
    func open(_ target: SourceTarget) {
        let key = item.playbackKey(season: target.season, episode: target.episode)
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
    func playBest(_ target: SourceTarget) {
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
}
