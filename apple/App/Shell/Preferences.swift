import Foundation
import NextupKit

/// The options behind Settings → Playback & Sources and Settings → Home.
struct Preferences: Codable, Equatable {
    // Playback
    var autoplayNextEpisode = true
    var upNextCountdown = 10
    var showSkipIntro = true
    var autoSkipIntro = false
    /// X-Ray (who is in the scene) over the player, for movies Amazon has it for.
    var showXRay = true
    /// ISO 639-2 code of the subtitles to turn on by themselves ("" = off).
    var subtitleLanguage = ""

    // Sources
    var sourceSort: SourceSort = .best
    var hideLowQualitySources = true
    /// 0 = no limit, else `StreamQuality.rawValue`.
    var maxQuality = 0
    var cachedFirst = true

    // Downloads
    var downloadMode: DownloadMode = .ask
    var seriesDownload: SeriesDownload = .season
    var nextEpisodeCount = 5
    /// 0 = no limit, else `StreamQuality.rawValue`. Only used when Nextup picks the source.
    var downloadMaxQuality = 0
    var downloadOverCellular = true

    // Home
    var showHero = true
    var showTop10 = true
    var showAddonCatalogs = true
    /// The user's arrangement of Home rows (row ids), from Edit Home.
    var homeRowOrder: [String] = []
    /// Rows switched on or off in Edit Home. Rows not listed use their default.
    var homeRowVisibility: [String: Bool] = [:]
    /// One Continue Watching row instead of separate Movies and Shows rows.
    var mergeContinueWatching = false
    /// Landscape artwork on catalog rows (the Flutter app's default), else posters.
    var landscapeCards = true
    var hideCardTitles = false

    // Watch
    var iptvPlaylists: [IPTVPlaylist] = []
    var keywordChannels: [KeywordChannel] = []
    /// How long each Stremio TV channel stays on one title.
    var channelSlotMinutes = 90

    // Collections (imported Nuvio / Flutter collection files)
    var collections: [HomeCollection] = []

    init() {}

    init(from decoder: Decoder) throws {
        // Every field is optional on disk, so new options never reset the saved ones.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences()
        autoplayNextEpisode = try c.decodeIfPresent(Bool.self, forKey: .autoplayNextEpisode) ?? d.autoplayNextEpisode
        upNextCountdown = try c.decodeIfPresent(Int.self, forKey: .upNextCountdown) ?? d.upNextCountdown
        showSkipIntro = try c.decodeIfPresent(Bool.self, forKey: .showSkipIntro) ?? d.showSkipIntro
        autoSkipIntro = try c.decodeIfPresent(Bool.self, forKey: .autoSkipIntro) ?? d.autoSkipIntro
        showXRay = try c.decodeIfPresent(Bool.self, forKey: .showXRay) ?? d.showXRay
        subtitleLanguage = try c.decodeIfPresent(String.self, forKey: .subtitleLanguage) ?? d.subtitleLanguage
        sourceSort = try c.decodeIfPresent(SourceSort.self, forKey: .sourceSort) ?? d.sourceSort
        hideLowQualitySources = try c.decodeIfPresent(Bool.self, forKey: .hideLowQualitySources) ?? d.hideLowQualitySources
        maxQuality = try c.decodeIfPresent(Int.self, forKey: .maxQuality) ?? d.maxQuality
        cachedFirst = try c.decodeIfPresent(Bool.self, forKey: .cachedFirst) ?? d.cachedFirst
        downloadMode = try c.decodeIfPresent(DownloadMode.self, forKey: .downloadMode) ?? d.downloadMode
        seriesDownload = try c.decodeIfPresent(SeriesDownload.self, forKey: .seriesDownload) ?? d.seriesDownload
        nextEpisodeCount = try c.decodeIfPresent(Int.self, forKey: .nextEpisodeCount) ?? d.nextEpisodeCount
        downloadMaxQuality = try c.decodeIfPresent(Int.self, forKey: .downloadMaxQuality) ?? d.downloadMaxQuality
        downloadOverCellular = try c.decodeIfPresent(Bool.self, forKey: .downloadOverCellular) ?? d.downloadOverCellular
        showHero = try c.decodeIfPresent(Bool.self, forKey: .showHero) ?? d.showHero
        showTop10 = try c.decodeIfPresent(Bool.self, forKey: .showTop10) ?? d.showTop10
        showAddonCatalogs = try c.decodeIfPresent(Bool.self, forKey: .showAddonCatalogs) ?? d.showAddonCatalogs
        homeRowOrder = try c.decodeIfPresent([String].self, forKey: .homeRowOrder) ?? d.homeRowOrder
        homeRowVisibility = try c.decodeIfPresent([String: Bool].self, forKey: .homeRowVisibility) ?? d.homeRowVisibility
        mergeContinueWatching = try c.decodeIfPresent(Bool.self, forKey: .mergeContinueWatching) ?? d.mergeContinueWatching
        landscapeCards = try c.decodeIfPresent(Bool.self, forKey: .landscapeCards) ?? d.landscapeCards
        hideCardTitles = try c.decodeIfPresent(Bool.self, forKey: .hideCardTitles) ?? d.hideCardTitles
        iptvPlaylists = try c.decodeIfPresent([IPTVPlaylist].self, forKey: .iptvPlaylists) ?? d.iptvPlaylists
        keywordChannels = try c.decodeIfPresent([KeywordChannel].self, forKey: .keywordChannels) ?? d.keywordChannels
        channelSlotMinutes = try c.decodeIfPresent(Int.self, forKey: .channelSlotMinutes) ?? d.channelSlotMinutes
        collections = try c.decodeIfPresent([HomeCollection].self, forKey: .collections) ?? d.collections
    }

    /// Applies the source options: drops what should be hidden, then orders the rest.
    func arrange(_ streams: [StremioStream], sort: SourceSort? = nil) -> [StremioStream] {
        let entries = streams.enumerated().map { (offset: $0.offset, stream: $0.element, traits: $0.element.traits) }
        let kept = entries.filter { entry in
            if hideLowQualitySources, entry.traits.isLowQualitySource { return false }
            if maxQuality > 0, entry.traits.quality.rawValue > maxQuality { return false }
            return true
        }
        let order = sort ?? sourceSort
        return kept.sorted { a, b in
            if cachedFirst, order != .addon, (a.traits.cache == .cached) != (b.traits.cache == .cached) {
                return a.traits.cache == .cached
            }
            switch order {
            case .addon: return a.offset < b.offset
            case .best:
                if a.traits.quality != b.traits.quality { return a.traits.quality > b.traits.quality }
                if a.traits.hdr.isEmpty != b.traits.hdr.isEmpty { return !a.traits.hdr.isEmpty }
                return a.offset < b.offset
            case .size: return (a.traits.sizeBytes ?? 0) > (b.traits.sizeBytes ?? 0)
            case .seeders: return (a.traits.seeders ?? -1) > (b.traits.seeders ?? -1)
            }
        }.map(\.stream)
    }
}

enum SourceSort: String, Codable, CaseIterable, Identifiable {
    case best, addon, size, seeders
    var id: String { rawValue }
    var title: String {
        switch self {
        case .best: return "Best First"
        case .addon: return "Addon Order"
        case .size: return "Largest First"
        case .seeders: return "Most Seeders"
        }
    }
}

/// What the Download button does, as in the Flutter app.
enum DownloadMode: String, Codable, CaseIterable, Identifiable {
    case ask, automatic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ask: return "Choose a Source"
        case .automatic: return "Best Source Automatically"
        }
    }
}

/// How much of a show one Download press queues.
enum SeriesDownload: String, Codable, CaseIterable, Identifiable {
    case episode, next, season
    var id: String { rawValue }
    var title: String {
        switch self {
        case .episode: return "This Episode"
        case .next: return "Next Episodes"
        case .season: return "Whole Season"
        }
    }
}
