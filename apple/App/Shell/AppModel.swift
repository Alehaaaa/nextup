import Foundation
import Observation
import NextupKit

/// App-wide state shared by every screen on iPhone, iPad and Mac.
@MainActor
@Observable
final class AppModel {
    let secrets: SecretStoring
    let defaults: DefaultsStore
    let progress: WatchProgressStore
    let addonClient = AddonClient()
    let trakt: TraktClient
    let simkl: SimklClient
    let mdblist: MDBListClient
    /// The user's MDBList lists, for Discover and Home. Loaded by `refreshMDBListLists()`.
    var mdblistLists: [MDBListClient.UserList] = []
    let downloads: DownloadManager

    var addons: [InstalledAddon] { didSet { defaults.save(addons, key: Keys.addons); settingsChanged() } }
    var preferredDebrid: DebridService? {
        didSet { defaults.defaults.set(preferredDebrid?.rawValue, forKey: Keys.preferredDebrid) }
    }
    var preferences: Preferences {
        didSet {
            defaults.save(preferences, key: Keys.preferences)
            downloads.allowsCellular = preferences.downloadOverCellular
        }
    }
    /// Saved on this device; shown as Home rows and in Discover.
    var favorites: [MediaItem] { didSet { defaults.save(favorites, key: Keys.favorites); settingsChanged() } }
    var watchlist: [MediaItem] { didSet { defaults.save(watchlist, key: Keys.watchlist); settingsChanged() } }
    /// iPhone/iPad open Settings as a sheet from the gear button; the Mac uses its Settings window.
    var showingSettings = false
    /// Newer builds in the SideStore source; checked on launch and from Settings → About.
    let updates = UpdateChecker()

    /// Bumped when Continue Watching changes so rails reload.
    private(set) var progressRevision = 0
    /// Bumped when an account or token changes.
    private(set) var accountsRevision = 0

    /// What each Home row last loaded, so rows keep their titles while they reload.
    @ObservationIgnored var homeRowCache: [String: HomeRowState] = [:]
    /// Shows whose auto-downloads are being topped up right now.
    @ObservationIgnored var autoDownloadsRunning: Set<String> = []
    /// The finished episode each show last topped up after, so it happens once per episode.
    @ObservationIgnored var autoDownloadTriggers: [String: String] = [:]

    /// A stream the system player could not open; Root shows a system alert offering other players.
    var playbackFailure: PlaybackFailure?

    init(secrets: SecretStoring = KeychainSecretStore(), defaults: DefaultsStore = DefaultsStore()) {
        self.secrets = secrets
        self.defaults = defaults
        self.progress = WatchProgressStore(store: defaults)
        self.trakt = TraktClient(secrets: secrets)
        self.simkl = SimklClient(secrets: secrets)
        self.mdblist = MDBListClient(secrets: secrets)
        self.downloads = DownloadManager(defaults: defaults)
        self.addons = defaults.load([InstalledAddon].self, key: Keys.addons) ?? []
        self.favorites = defaults.load([MediaItem].self, key: Keys.favorites) ?? []
        self.watchlist = defaults.load([MediaItem].self, key: Keys.watchlist) ?? []
        self.preferences = defaults.load(Preferences.self, key: Keys.preferences) ?? Preferences()
        self.preferredDebrid = defaults.defaults.string(forKey: Keys.preferredDebrid).flatMap(DebridService.init(rawValue:))
        downloads.allowsCellular = preferences.downloadOverCellular
        seedBuildTimeTMDBToken()
        downloads.onStart = { [weak self] record in self?.keepForOffline(record) }
    }

    enum Keys {
        static let addons = "nextup.addons.v1"
        static let preferredDebrid = "nextup.preferredDebrid"
        static let favorites = "nextup.favorites.v1"
        static let watchlist = "nextup.watchlist.v1"
        static let settingsChangedAt = "nextup.settingsChangedAt"
        static let preferences = "nextup.preferences.v1"
    }

    // MARK: Sync

    /// Set while a synced state is applied, so applying it does not count as a new local change.
    private var applyingSync = false

    private func settingsChanged() {
        guard !applyingSync else { return }
        defaults.defaults.set(Date().timeIntervalSinceReferenceDate, forKey: Keys.settingsChangedAt)
    }

    func syncState() -> SyncState {
        var values: [String: String] = [:]
        for key in SecretKey.synced { if let value = secrets.string(for: key), !value.isEmpty { values[key] = value } }
        return SyncState(settingsChangedAt: Date(timeIntervalSinceReferenceDate: defaults.defaults.double(forKey: Keys.settingsChangedAt)),
                         addons: addons, favorites: favorites, watchlist: watchlist,
                         secrets: values, progress: progress.all())
    }

    func apply(_ state: SyncState) {
        applyingSync = true
        defer { applyingSync = false }
        if addons != state.addons { addons = state.addons }
        if favorites != state.favorites { favorites = state.favorites }
        if watchlist != state.watchlist { watchlist = state.watchlist }
        for key in SecretKey.synced where secrets.string(for: key) != state.secrets[key] {
            // Trakt rotates refresh tokens: never replace a session with an older one.
            if key == SecretKey.traktSession, let local = trakt.session,
               let remote = state.secrets[key].flatMap({ try? JSONDecoder().decode(TraktSession.self, from: Data($0.utf8)) }),
               local.expiresAt > remote.expiresAt { continue }
            secrets.set(state.secrets[key], for: key)
        }
        defaults.defaults.set(state.settingsChangedAt.timeIntervalSinceReferenceDate, forKey: Keys.settingsChangedAt)
        progress.replaceAll(state.progress)
        progressRevision += 1
        accountsRevision += 1
    }

    // MARK: Metadata

    var tmdb: TMDBClient {
        let secrets = self.secrets
        return TMDBClient { secrets.string(for: SecretKey.tmdbToken) }
    }

    var hasTMDB: Bool { !(secrets.string(for: SecretKey.tmdbToken) ?? "").isEmpty }

    /// Builds pass a token through Info.plist (`NXTMDBToken`, from the TMDB_READ_ACCESS_TOKEN build setting).
    private func seedBuildTimeTMDBToken() {
        guard !hasTMDB,
              let token = Bundle.main.object(forInfoDictionaryKey: "NXTMDBToken") as? String,
              !token.isEmpty, !token.hasPrefix("$(") else { return }
        secrets.set(token, for: SecretKey.tmdbToken)
    }

    func setSecret(_ value: String?, for key: String) {
        secrets.set(value?.trimmingCharacters(in: .whitespacesAndNewlines), for: key)
        accountsChanged()
    }

    /// Tells screens that depend on accounts (Home, Discover) to reload.
    func accountsChanged() {
        accountsRevision += 1
        settingsChanged()
    }

    func secret(_ key: String) -> String { secrets.string(for: key) ?? "" }

    // MARK: Debrid

    var configuredDebrid: [DebridService] {
        DebridService.allCases.filter { !(secrets.string(for: $0.secretKey) ?? "").isEmpty }
    }

    /// The service used to play torrents: the preferred one if it is set up, else the first one that is.
    var activeDebrid: DebridProvider? {
        let configured = configuredDebrid
        let service = preferredDebrid.flatMap { configured.contains($0) ? $0 : nil } ?? configured.first
        return service.flatMap { DebridFactory.provider($0, secrets: secrets) }
    }

    // MARK: Addons

    func install(addonURL: String) async throws {
        let addon = try await addonClient.install(addonURL)
        if let index = addons.firstIndex(where: { $0.manifest.id == addon.manifest.id }) {
            addons[index] = addon
        } else {
            addons.append(addon)
        }
    }

    func removeAddons(at offsets: IndexSet) {
        addons.remove(atOffsets: offsets)
    }

    func moveAddons(from source: IndexSet, to destination: Int) {
        addons.move(fromOffsets: source, toOffset: destination)
    }

    // MARK: Providers

    /// Torrent providers (the Flutter app's downloadable search engines).
    let providers = ProviderStore()
    /// Bumped when providers are installed, removed or switched on/off.
    private(set) var providersRevision = 0
    func providersChanged() { providersRevision += 1 }

    /// Every source for a movie or episode: addon streams first, then provider results not
    /// already listed (same torrent hash). `update` gets the list each time more arrives, with
    /// how many providers are still working, so the sources sheet fills in as answers come.
    func streams(for target: SourceTarget, includeProviders: Bool = true,
                 update: @MainActor (StreamLookup, _ pendingProviders: Int) -> Void = { _, _ in }) async -> StreamLookup {
        let started = Date()
        var item = target.item
        // Addons find titles by IMDb id. Titles opened from a TMDB row before their page has
        // loaded don't have it yet, which used to return no addon sources at all.
        if item.imdbID == nil, let tmdbID = item.tmdbID, tmdb.isConfigured {
            item.imdbID = try? await tmdb.externalIMDbID(kind: item.kind, tmdbID: tmdbID)
            if item.imdbID == nil { Log.error("No IMDb id for \(item.title); addons can't be asked", "sources") }
        }
        let addonsCopy = addons
        let client = addonClient
        var keyword = item.title
        if let s = target.season, let e = target.episode { keyword += String(format: " S%02dE%02d", s, e) }
        else if let year = item.year { keyword += " \(year)" }
        let query = TorrentQuery(imdbID: item.imdbID, keyword: keyword, isSeries: item.kind == .series,
                                 season: target.season, episode: target.episode)
        let engineCount = includeProviders ? providers.enabledEngines.filter(\.supportsTitles).count : 0
        let videoID = item.imdbID.map { AddonClient.videoID(imdbID: $0, season: target.season, episode: target.episode) }

        // Providers start at once, in the background; addons come first in the list.
        let providerStream = includeProviders ? providers.searchEach(query) : AsyncStream { $0.finish() }
        var lookup = StreamLookup(streams: [], failedAddons: [], askedAddons: 0)
        if let cached = addonStreamCache[Self.streamCacheKey(target)], Date().timeIntervalSince(cached.date) < 300 {
            lookup = await cached.task.value
        }
        if lookup.streams.isEmpty {
            lookup = await Self.addonStreams(client: client, addons: addonsCopy, type: item.kind.stremioType, id: videoID)
        }
        lookup.askedAddons += engineCount
        var pending = engineCount
        update(lookup, pending)
        Log.info("Addons answered in \(String(format: "%.1f", Date().timeIntervalSince(started))) s", "sources")

        var hashes = Set(lookup.streams.compactMap { $0.infoHash?.lowercased() })
        var fromProviders = 0
        for await (name, found) in providerStream {
            pending -= 1
            if let found {
                for result in found where hashes.insert(result.infoHash).inserted {
                    lookup.streams.append(result.stream)
                    fromProviders += 1
                }
            } else {
                lookup.failedAddons.append(name)
            }
            update(lookup, pending)
        }
        Log.info("\(item.title) \(target.season.map { "S\($0)" } ?? "")\(target.episode.map { "E\($0)" } ?? ""): \(lookup.streams.count) sources, \(fromProviders) from providers in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, failed: \(lookup.failedAddons.joined(separator: ", "))", "sources")
        return lookup
    }

    /// Addon answers fetched ahead of time (when a title page opens), kept for five minutes.
    @ObservationIgnored private var addonStreamCache: [String: (date: Date, task: Task<StreamLookup, Never>)] = [:]

    private static func streamCacheKey(_ target: SourceTarget) -> String {
        "\(target.item.id):\(target.season ?? 0):\(target.episode ?? 0)"
    }

    /// Starts asking the addons for a title's sources in the background, so Play finds them ready.
    func prefetchStreams(for target: SourceTarget) {
        let key = Self.streamCacheKey(target)
        if let cached = addonStreamCache[key], Date().timeIntervalSince(cached.date) < 300 { return }
        addonStreamCache = addonStreamCache.filter { Date().timeIntervalSince($0.value.date) < 300 }
        let client = addonClient, addons = self.addons, tmdb = self.tmdb
        var item = target.item
        let season = target.season, episode = target.episode
        let task = Task<StreamLookup, Never> {
            if item.imdbID == nil, let tmdbID = item.tmdbID, tmdb.isConfigured {
                item.imdbID = try? await tmdb.externalIMDbID(kind: item.kind, tmdbID: tmdbID)
            }
            let id = item.imdbID.map { AddonClient.videoID(imdbID: $0, season: season, episode: episode) }
            return await Self.addonStreams(client: client, addons: addons, type: item.kind.stremioType, id: id)
        }
        addonStreamCache[key] = (Date(), task)
    }

    nonisolated private static func addonStreams(client: AddonClient, addons: [InstalledAddon], type: String, id: String?) async -> StreamLookup {
        guard let id else { return StreamLookup(streams: [], failedAddons: [], askedAddons: 0) }
        return await client.streams(from: addons, type: type, id: id)
    }

    // MARK: Favorites and watchlist

    func isFavorite(_ item: MediaItem) -> Bool { favorites.contains { $0.id == item.id } }
    func isOnWatchlist(_ item: MediaItem) -> Bool { watchlist.contains { $0.id == item.id } }

    func toggleFavorite(_ item: MediaItem) {
        if isFavorite(item) { favorites.removeAll { $0.id == item.id } } else { favorites.insert(item, at: 0) }
    }

    func toggleWatchlist(_ item: MediaItem) {
        if isOnWatchlist(item) { watchlist.removeAll { $0.id == item.id } } else { watchlist.insert(item, at: 0) }
    }

    /// Marks a movie finished: it leaves Continue Watching and Trakt hears about it.
    func markWatched(_ item: MediaItem, season: Int? = nil, episode: Int? = nil) {
        record(WatchProgress(item: item, season: season, episode: episode, position: 1, duration: 1))
        let ep = season.flatMap { s in episode.map { (season: s, number: $0) } }
        scrobble(.stop, item: item, episode: ep, progress: 100)
    }

    // MARK: Resolving sources

    enum ResolveError: LocalizedError {
        case noDebrid, nothingPlayable
        var errorDescription: String? {
            switch self {
            case .noDebrid: return "Connect Real-Debrid, TorBox or AllDebrid in Settings to use torrent sources."
            case .nothingPlayable: return "None of the sources could be opened."
            }
        }
    }

    /// Turns one addon stream into a URL the player or the downloader can open.
    func resolve(_ stream: StremioStream, for target: SourceTarget) async throws -> ResolvedStream {
        do {
            let resolved = try await resolveStream(stream, for: target)
            Log.info("Resolved \(stream.headline) → \(Log.redact(resolved.url))", "sources")
            return resolved
        } catch {
            Log.error("Could not open \(stream.headline): \(Log.describe(error))", "sources")
            throw error
        }
    }

    private func resolveStream(_ stream: StremioStream, for target: SourceTarget) async throws -> ResolvedStream {
        if let direct = stream.url, let url = URL(string: direct) {
            return ResolvedStream(url: url, filename: stream.behaviorHints?.filename, sizeBytes: stream.sizeBytes)
        }
        guard let magnet = stream.magnet else { throw DebridError.noPlayableFile }
        guard let debrid = activeDebrid else { throw ResolveError.noDebrid }
        let hint = FileHint(fileIndex: stream.fileIdx, filename: stream.behaviorHints?.filename,
                            season: target.season, episode: target.episode)
        return try await debrid.resolve(magnet: magnet, hint: hint)
    }

    /// Picks a source without asking: best quality first, trying a few until one opens.
    /// Used by automatic downloads, Up Next and Play Best Source. Downloads also respect the
    /// download quality cap.
    func autoResolve(_ target: SourceTarget, attempts: Int = 4) async throws -> ResolvedStream {
        // Addons answer in a second or two and usually have cached debrid links; providers are
        // only waited for when the addons have nothing that opens.
        var tried = Set<String>()
        for includeProviders in [false, true] {
            let lookup = await streams(for: target, includeProviders: includeProviders)
            let cap = target.intent == .download ? preferences.downloadMaxQuality : 0
            let ranked = preferences.arrange(lookup.streams, sort: .best)
                .filter { $0.url != nil || ($0.infoHash != nil && activeDebrid != nil) }
                .filter { cap == 0 || $0.traits.quality.rawValue <= cap }
                .filter { !tried.contains($0.id) }
            for stream in ranked.prefix(attempts) {
                tried.insert(stream.id)
                if let resolved = try? await resolve(stream, for: target) { return resolved }
            }
        }
        throw ResolveError.nothingPlayable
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
        for episode in episodes where downloads.record(for: "\(item.id):\(episode.season):\(episode.number)") == nil {
            let target = SourceTarget(item: item, season: episode.season, episode: episode.number,
                                      episodeTitle: episode.title, intent: .download)
            if await downloadAutomatically(target) { started += 1 }
        }
        return started
    }

    // MARK: Next episode

    /// The episode after this one: next in the season, else the first of the next season.
    func nextEpisode(after item: MediaItem, season: Int, episode: Int) async -> Episode? {
        if let list = await episodes(of: item, season: season), let next = list.first(where: { $0.number == episode + 1 }) {
            return next
        }
        if let list = await episodes(of: item, season: season + 1), let first = list.min(by: { $0.number < $1.number }) {
            return first
        }
        return nil
    }

    /// Any aired episode of a show, for channels that land on a series.
    func randomEpisode(of item: MediaItem) async -> Episode? {
        if let imdb = item.imdbID, let meta = try? await addonClient.meta(from: addons, type: "series", id: imdb) {
            let aired = meta.episodes.filter { $0.season > 0 }
            if let pick = aired.randomElement() { return pick }
        }
        if let tmdbID = item.tmdbID, tmdb.isConfigured,
           let detail = try? await tmdb.detail(kind: .series, tmdbID: tmdbID),
           let season = detail.seasons.filter({ $0.number > 0 }).randomElement() {
            return await episodes(of: item, season: season.number)?.randomElement()
        }
        return nil
    }

    func episodes(of item: MediaItem, season: Int) async -> [Episode]? {
        if let tmdbID = item.tmdbID, tmdb.isConfigured {
            return try? await tmdb.season(tmdbID: tmdbID, number: season)
        }
        guard let imdb = item.imdbID,
              let meta = try? await addonClient.meta(from: addons, type: "series", id: imdb) else { return nil }
        return meta.episodes.filter { $0.season == season }
    }

    /// A ready-to-play request for an episode: the downloaded file if there is one, else a source picked automatically.
    func playbackRequest(for item: MediaItem, episode: Episode) async throws -> PlaybackRequest {
        let key = "\(item.id):\(episode.season):\(episode.number)"
        if let local = downloads.localURL(for: key) {
            return PlaybackRequest(url: local, item: item, season: episode.season, episode: episode.number,
                                   episodeTitle: episode.title, sourceLabel: "Downloaded")
        }
        let target = SourceTarget(item: item, season: episode.season, episode: episode.number, episodeTitle: episode.title)
        let resolved = try await autoResolve(target)
        return PlaybackRequest(url: resolved.url, item: item, season: episode.season, episode: episode.number,
                               episodeTitle: episode.title, sourceLabel: nil)
    }

    // MARK: Progress

    func continueWatching() -> [WatchProgress] {
        _ = progressRevision
        return progress.all()
    }

    func record(_ entry: WatchProgress) {
        progress.record(entry)
        progressRevision += 1
        // Finishing an episode of a show that keeps its next episodes: queue the one that's now due.
        if entry.season != nil, entry.isFinished, downloads.autoDownloadCount(for: entry.item.id) > 0,
           autoDownloadTriggers[entry.item.id] != entry.playbackKey {
            autoDownloadTriggers[entry.item.id] = entry.playbackKey
            Task { await topUpAutoDownloads(for: entry.item) }
        }
    }

    func removeFromContinueWatching(_ id: String) {
        progress.remove(id)
        progressRevision += 1
    }
}

/// Everything the player needs, so a Mac player window can be restored from it.
struct PlaybackRequest: Codable, Hashable, Identifiable {
    var url: URL
    var item: MediaItem
    var season: Int?
    var episode: Int?
    var episodeTitle: String?
    var sourceLabel: String?
    /// A separate audio stream to play with `url` (YouTube serves HD video without sound).
    var audioURL: URL? = nil
    /// A trailer or clip: no resume, progress, Trakt, subtitles or Up Next.
    var clip: Bool? = nil

    var id: String { url.absoluteString }
    var isClip: Bool { clip ?? false }

    var displayTitle: String {
        guard let season, let episode else { return item.title }
        let code = String(format: "S%02dE%02d", season, episode)
        return "\(item.title) · \(code)" + (episodeTitle.map { " · \($0)" } ?? "")
    }

    var playbackKey: String {
        guard let season, let episode else { return item.id }
        return "\(item.id):\(season):\(episode)"
    }
}
