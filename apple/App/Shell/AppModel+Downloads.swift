import Foundation
import NextupKit

extension AppModel {
    /// Fetches the title's page data when a download starts, so its detail page (the same one
    /// Home opens) loads from the cache when the device is offline.
    func keepForOffline(_ record: DownloadRecord) {
        let item = record.item
        Task {
            _ = await ratings(for: item)
            let tmdb = self.tmdb
            guard tmdb.isConfigured else {
                if item.kind == .series, let imdb = item.imdbID {
                    _ = try? await addonClient.meta(from: addons, type: "series", id: imdb)
                }
                return
            }
            var tmdbID = item.tmdbID
            if tmdbID == nil, let imdb = item.imdbID { tmdbID = try? await tmdb.find(imdbID: imdb)?.tmdbID }
            guard let tmdbID else { return }
            _ = try? await tmdb.detail(kind: item.kind, tmdbID: tmdbID)
            if let season = record.season { _ = try? await tmdb.season(tmdbID: tmdbID, number: season) }
        }
    }

    /// Sets how many upcoming episodes a show keeps downloaded (0 turns it off) and queues them.
    func setAutoDownload(_ item: MediaItem, count: Int) {
        downloads.setAutoDownload(item, count: count)
        if count > 0 { Task { await topUpAutoDownloads(for: item) } }
    }

    /// Every show with auto-download, when the app opens.
    func topUpAllAutoDownloads() async {
        for rule in downloads.autoRules.values { await topUpAutoDownloads(for: rule.item) }
    }

    /// Queues whichever of the show's next episodes aren't on the device yet: from the episode
    /// Play would start (where Continue Watching is, else the first), as many as the show keeps.
    /// Already-downloaded episodes count; unaired ones stop the list.
    func topUpAutoDownloads(for item: MediaItem) async {
        let count = downloads.autoDownloadCount(for: item.id)
        guard count > 0, autoDownloadsRunning.insert(item.id).inserted else { return }
        defer { autoDownloadsRunning.remove(item.id) }
        var upcoming: [Episode] = []
        var next = await firstEpisodeToKeep(item)
        while let episode = next, upcoming.count < count {
            if let aired = episode.airDate, aired > Date() { break }
            upcoming.append(episode)
            next = await nextEpisode(after: item, season: episode.season, episode: episode.number)
        }
        let missing = upcoming.filter { downloads.record(for: item.playbackKey(season: $0.season, episode: $0.number)) == nil }
        guard !missing.isEmpty else { return }
        let started = await downloadEpisodes(item: item, episodes: missing)
        Log.info("Auto-download \(item.title): queued \(started) of \(missing.count) episodes", "downloads")
    }

    private func firstEpisodeToKeep(_ item: MediaItem) async -> Episode? {
        if let entry = continueWatching().first(where: { $0.id == item.id }), let s = entry.season, let e = entry.episode {
            if entry.isFinished { return await nextEpisode(after: item, season: s, episode: e) }
            if let current = await episodes(of: item, season: s)?.first(where: { $0.number == e }) { return current }
        }
        return await episodes(of: item, season: 1)?.min { $0.number < $1.number }
    }

    /// Downloads one movie or episode with the best source. Returns false when nothing could be opened.
    @discardableResult
    func downloadAutomatically(_ target: SourceTarget) async -> Bool {
        var target = target
        target.intent = .download
        guard let resolved = try? await autoResolve(target) else { return false }
        downloads.start(url: resolved.url, item: target.item, season: target.season, episode: target.episode,
                        episodeTitle: target.episodeTitle, filename: resolved.filename)
        return true
    }

    /// Queues several episodes, picking sources automatically. Returns how many started.
    func downloadEpisodes(item: MediaItem, episodes: [Episode]) async -> Int {
        var started = 0
        for episode in episodes where downloads.record(for: item.playbackKey(season: episode.season, episode: episode.number)) == nil {
            let target = SourceTarget(item: item, season: episode.season, episode: episode.number,
                                      episodeTitle: episode.title, intent: .download)
            if await downloadAutomatically(target) { started += 1 }
        }
        return started
    }
}
