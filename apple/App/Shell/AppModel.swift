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
    /// Your Trakt lists and the ones you liked, for Discover and Home. Loaded by `refreshTraktLists()`.
    var traktLists: [TraktList] = []
    /// Popular public Trakt lists, for Discover.
    var traktPopularLists: [TraktList] = []
    /// Everything watched: Trakt's full history plus this device's. Saved to a file on change.
    var watchedHistory: WatchedHistory { didSet { historyStore.update { [watchedHistory] in $0 = watchedHistory } } }
    let historyStore = WatchedHistoryStore()
    /// When Trakt's activity was last checked, so foregrounding the app often doesn't refetch.
    @ObservationIgnored var historyCheckedAt: Date?
    @ObservationIgnored var historyRefresh: Task<Void, Never>?
    /// Trakt's Up Next and hidden shows, worked out once per history change.
    @ObservationIgnored var upNextCache: (activity: String, entries: [TraktPausedEntry])?
    /// Which watched titles the "Because You Watched" rows start from; changes every launch and refresh.
    @ObservationIgnored var becauseRotation = Int.random(in: 0..<997)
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
    /// The connected trackers' watchlists as last loaded; a service missing here hasn't loaded (or failed).
    var remoteWatchlists: [WatchlistService: [MediaItem]] = [:]
    @ObservationIgnored var remoteWatchlistsLoaded: (at: Date, accounts: Int)?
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
    /// A Downloads folder scan is running; another request runs it once more afterwards.
    @ObservationIgnored var folderSyncRunning = false
    @ObservationIgnored var folderSyncAgain = false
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
        self.watchedHistory = WatchedHistoryStore().history
        self.addons = defaults.load([InstalledAddon].self, key: Keys.addons) ?? []
        self.favorites = defaults.load([MediaItem].self, key: Keys.favorites) ?? []
        self.watchlist = defaults.load([MediaItem].self, key: Keys.watchlist) ?? []
        self.preferences = defaults.load(Preferences.self, key: Keys.preferences) ?? Preferences()
        self.preferredDebrid = defaults.defaults.string(forKey: Keys.preferredDebrid).flatMap(DebridService.init(rawValue:))
        downloads.allowsCellular = preferences.downloadOverCellular
        seedBuildTimeTMDBToken()
        downloads.onStart = { [weak self] record in self?.keepForOffline(record) }
        downloads.onFolderChange = { [weak self] in Task { await self?.syncDownloadsFolder() } }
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

    /// Addon answers fetched ahead of time (when a title page opens), kept for five minutes.
    /// Used by AppModel+Sources.
    @ObservationIgnored var addonStreamCache: [String: (date: Date, task: Task<StreamLookup, Never>)] = [:]

    // MARK: Favorites and watchlist

    func isFavorite(_ item: MediaItem) -> Bool { favorites.contains { $0.id == item.id } }

    func toggleFavorite(_ item: MediaItem) {
        if isFavorite(item) { favorites.removeAll { $0.id == item.id } } else { favorites.insert(item, at: 0) }
    }

    /// Marks a movie or episode finished: it leaves Continue Watching, joins the watched history,
    /// and Trakt (history), Simkl and MDBList (scrobble) hear about it.
    func markWatched(_ item: MediaItem, season: Int? = nil, episode: Int? = nil) {
        setWatched(true, item: item, season: season, episodes: episode.map { [$0] } ?? [])
        guard simkl.isSignedIn || mdblist.isConfigured else { return }
        let ep = season.flatMap { s in episode.map { (season: s, number: $0) } }
        scrobble(.stop, item: item, episode: ep, progress: 100, trakt: false)
    }

    // MARK: Progress

    func continueWatching() -> [WatchProgress] {
        _ = progressRevision
        return progress.all()
    }

    func record(_ entry: WatchProgress) {
        progress.record(entry)
        progressRevision += 1
        if entry.isFinished, !(entry.position == 1 && entry.duration == 1) {
            // Played to the end here: the scrobble tells Trakt, so its copy can show it at once.
            let episodes = entry.season.flatMap { s in entry.episode.map { [(season: s, episode: $0)] } } ?? []
            watchedHistory.set(true, item: entry.item, episodes: episodes, alsoTrakt: trakt.isSignedIn)
        }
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
        return "\(item.title) · " + Episode.formatLine(season: season, episode: episode, title: episodeTitle)
    }

    var playbackKey: String { item.playbackKey(season: season, episode: episode) }
}
