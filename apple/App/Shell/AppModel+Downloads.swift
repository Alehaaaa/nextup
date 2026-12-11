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

// MARK: Downloads folder

extension AppModel {
    /// Keeps Downloads in step with the folder: video files added by hand are matched to their
    /// title and listed, and downloads whose file was deleted by hand disappear. Runs at launch,
    /// when the app comes back, when Downloads opens and whenever the folder changes.
    func syncDownloadsFolder() async {
        guard !folderSyncRunning else {
            folderSyncAgain = true
            return
        }
        folderSyncRunning = true
        defer { folderSyncRunning = false }
        repeat {
            folderSyncAgain = false
            for file in downloads.untrackedFiles() {
                let release = ReleaseName(file.lastPathComponent)
                let item = await matchRelease(release)
                // The file may have been moved away while the title was looked up.
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                let episode = release.episode
                downloads.adopt(file: file, item: item, season: episode == nil ? nil : (release.season ?? 1), episode: episode)
                Log.info("Downloads folder: added \(file.lastPathComponent) as \(item.title)", "downloads")
            }
            let dropped = downloads.refreshFromFolder()
            if dropped > 0 { Log.info("Downloads folder: \(dropped) removed by hand", "downloads") }
        } while folderSyncAgain
    }

    /// The title a release name ("Show.Name.S02E05.1080p.mkv") belongs to: a title the app already
    /// knows first (offline, and keeps progress together), then TMDB, else one named after the file.
    func matchRelease(_ release: ReleaseName) async -> MediaItem {
        let kind: MediaKind = release.episode != nil ? .series : .movie
        let name = Self.matchKey(release.title)
        let known = downloads.records.map(\.item) + continueWatching().map(\.item) + watchlist + favorites
        if let hit = known.first(where: {
            $0.kind == kind && Self.matchKey($0.title) == name && (release.year == nil || $0.year == nil || $0.year == release.year)
        }) {
            return hit
        }
        let fallback = MediaItem(kind: kind, title: release.title, year: release.year)
        guard tmdb.isConfigured, let results = try? await tmdb.search(release.title) else { return fallback }
        let sameKind = results.filter { $0.kind == kind }
        guard var best = sameKind.first(where: { release.year == nil || $0.year == release.year }) ?? sameKind.first else {
            return fallback
        }
        // With its IMDb id the title keys like everywhere else (progress, addons, Trakt).
        if best.imdbID == nil, let id = best.tmdbID, let imdb = (try? await tmdb.detail(kind: kind, tmdbID: id))?.item.imdbID {
            best.imdbID = imdb
        }
        return best
    }

    private static func matchKey(_ title: String) -> String {
        title.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
