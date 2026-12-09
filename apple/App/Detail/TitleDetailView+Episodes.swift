import SwiftUI
import NextupKit

/// The show's downloaded episodes and the season rail, with each episode's menu.
extension TitleDetailView {
    func downloadRecord(for episode: Episode) -> DownloadRecord? {
        model.downloads.record(for: item.playbackKey(season: episode.season, episode: episode.number))
    }

    /// Every episode of this show on the device or on its way, in order.
    var downloadedEpisodes: [DownloadRecord] {
        model.downloads.downloadedEpisodes(of: item)
            .sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
    }

    var downloadedSeasonsKey: [Int] {
        Array(Set(downloadedEpisodes.compactMap(\.season))).sorted()
    }

    /// Stills and synopses for the downloaded episodes (from the cache when offline).
    func loadDownloadedEpisodeInfo() async {
        for season in downloadedSeasonsKey where !downloadedEpisodeInfo.keys.contains(where: { $0.hasPrefix("S\(season)E") }) {
            for episode in await model.episodes(of: item, season: season) ?? [] {
                downloadedEpisodeInfo[episode.id] = episode
            }
        }
    }

    func episode(for record: DownloadRecord) -> Episode {
        let season = record.season ?? 1, number = record.episode ?? 1
        if let known = downloadedEpisodeInfo["S\(season)E\(number)"] ?? episodes.first(where: { $0.season == season && $0.number == number }) {
            return known
        }
        return Episode(season: season, number: number, title: record.episodeTitle ?? "Episode \(number)")
    }

    /// The show's episodes on this device, above the season rail; they play offline.
    @ViewBuilder
    var downloadedSection: some View {
        let records = downloadedEpisodes
        let keep = model.downloads.autoDownloadCount(for: item.id)
        if !records.isEmpty || keep > 0 {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Downloaded").font(.headline)
                    Spacer()
                    Menu {
                        AutoDownloadPicker(item: item, inline: true)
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
    var episodesSection: some View {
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
    var seasonMenu: some View {
        HStack(alignment: .firstTextBaseline) {
            seasonPicker
            Spacer()
            if !episodes.isEmpty {
                let numbers = episodes.map(\.number)
                let allWatched = episodes.allSatisfy(isWatched)
                Menu {
                    if allWatched {
                        Button { model.setWatched(false, item: item, season: season, episodes: numbers) } label: {
                            Label("Mark Season as Unwatched", systemImage: "eye.slash")
                        }
                    } else {
                        Button { model.setWatched(true, item: item, season: season, episodes: numbers) } label: {
                            Label("Mark Season as Watched", systemImage: "checkmark.circle")
                        }
                    }
                } label: {
                    Image(systemName: allWatched ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(allWatched ? "Season watched" : "Mark season")
            }
        }
    }

    @ViewBuilder
    var seasonPicker: some View {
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
    func episodeMenu(_ episode: Episode) -> some View {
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
        if isWatched(episode) {
            Button { model.setWatched(false, item: item, season: episode.season, episodes: [episode.number]) } label: {
                Label("Mark as Unwatched", systemImage: "eye.slash")
            }
        } else {
            Button { model.markWatched(item, season: episode.season, episode: episode.number) } label: {
                Label("Mark as Watched", systemImage: "checkmark.circle")
            }
            // Everything up to here, for catching up on a show watched elsewhere.
            let earlier = episodes.filter { $0.season == episode.season && $0.number <= episode.number }.map(\.number)
            if earlier.count > 1 {
                Button { model.setWatched(true, item: item, season: episode.season, episodes: earlier) } label: {
                    Label("Mark Watched Up to Here", systemImage: "checkmark.circle.badge.plus")
                }
            }
        }
    }

    func openSources(for episode: Episode, intent: SourceIntent = .play) {
        open(SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title, intent: intent))
    }

    /// Finished, or before the episode Continue Watching is on.
    func isWatched(_ episode: Episode) -> Bool {
        model.isEpisodeWatched(item, season: episode.season, episode: episode.number)
    }

    func progress(for episode: Episode) -> Double? {
        let key = item.playbackKey(season: episode.season, episode: episode.number)
        guard let position = model.progress.position(for: key), let runtime = episode.runtimeMinutes, runtime > 0 else { return nil }
        return min(1, position / Double(runtime * 60))
    }

    func loadEpisodes() async {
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
