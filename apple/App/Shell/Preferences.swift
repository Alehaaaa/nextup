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
    /// Codec, quality floor, HDR and size limits, applied everywhere sources are listed or picked.
    var sourceFilters = SourceFilters()
    /// What Play does: open the sources sheet, or start the best source straight away.
    var playMode: PlayMode = .ask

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
    /// One Watchlist row: this device's, Trakt's, Simkl's Plan to Watch and MDBList's, movies and shows together.
    var mergeWatchlists = false
    /// Landscape artwork on catalog rows (the Flutter app's default), else posters.
    var landscapeCards = true
    var hideCardTitles = false
    /// Blur the stills, titles and synopses of episodes not watched yet (details and downloads).
    var hideSpoilers = false
    /// Leave watched titles out of Trakt charts, recommendations and Because You Watched.
    var hideWatchedInDiscovery = false

    // Watch
    var iptvPlaylists: [IPTVPlaylist] = []
    var keywordChannels: [KeywordChannel] = []
    /// How long each Stremio TV channel stays on one title.
    var channelSlotMinutes = 90
    /// Shortcuts pinned to the top right of Home, next to Settings, in this order.
    var quickAccess: [QuickAccess] = [.clips]

    // Ratings
    /// Rating sources in the user's order; sources missing here follow in the default order.
    var ratingOrder: [RatingSource] = RatingSource.allCases
    /// Rating sources switched off (stored this way so new sources start on).
    var hiddenRatings: Set<RatingSource> = [.tmdb]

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
        sourceFilters = (try? c.decodeIfPresent(SourceFilters.self, forKey: .sourceFilters)) ?? d.sourceFilters
        playMode = (try? c.decodeIfPresent(PlayMode.self, forKey: .playMode)) ?? d.playMode
        ratingOrder = (try? c.decodeIfPresent([RatingSource].self, forKey: .ratingOrder)) ?? d.ratingOrder
        hiddenRatings = (try? c.decodeIfPresent(Set<RatingSource>.self, forKey: .hiddenRatings)) ?? d.hiddenRatings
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
        mergeWatchlists = (try? c.decodeIfPresent(Bool.self, forKey: .mergeWatchlists)) ?? d.mergeWatchlists
        landscapeCards = try c.decodeIfPresent(Bool.self, forKey: .landscapeCards) ?? d.landscapeCards
        hideCardTitles = try c.decodeIfPresent(Bool.self, forKey: .hideCardTitles) ?? d.hideCardTitles
        hideSpoilers = (try? c.decodeIfPresent(Bool.self, forKey: .hideSpoilers)) ?? d.hideSpoilers
        hideWatchedInDiscovery = (try? c.decodeIfPresent(Bool.self, forKey: .hideWatchedInDiscovery)) ?? d.hideWatchedInDiscovery
        iptvPlaylists = try c.decodeIfPresent([IPTVPlaylist].self, forKey: .iptvPlaylists) ?? d.iptvPlaylists
        keywordChannels = try c.decodeIfPresent([KeywordChannel].self, forKey: .keywordChannels) ?? d.keywordChannels
        channelSlotMinutes = try c.decodeIfPresent(Int.self, forKey: .channelSlotMinutes) ?? d.channelSlotMinutes
        collections = try c.decodeIfPresent([HomeCollection].self, forKey: .collections) ?? d.collections
        // Unknown shortcuts (from a newer build) are dropped rather than failing the whole decode.
        if let raw = try c.decodeIfPresent([String].self, forKey: .quickAccess) {
            quickAccess = raw.compactMap(QuickAccess.init(rawValue:))
        } else {
            quickAccess = d.quickAccess
        }
    }

    /// Applies the source options: drops what should be hidden, then orders the rest.
    /// `filtered: false` keeps everything (the sources sheet's Show All) and only sorts.
    func arrange(_ streams: [StremioStream], sort: SourceSort? = nil, filtered: Bool = true) -> [StremioStream] {
        let preferred = sourceFilters.preferredTags
        let ignored = sourceFilters.ignoredTags
        let entries = streams.enumerated().map { item in
            let text = item.element.releaseText
            return (offset: item.offset, stream: item.element, traits: item.element.traits,
                    ignored: SourceTags.containsAny(ignored, in: text), preference: SourceTags.count(preferred, in: text))
        }
        let kept = filtered ? entries.filter { allows($0.traits) && !$0.ignored } : entries
        let order = sort ?? sourceSort
        return kept.sorted { a, b in
            if cachedFirst, order != .addon, (a.traits.cache == .cached) != (b.traits.cache == .cached) {
                return a.traits.cache == .cached
            }
            // Sources with more of the preferred tags come first, whatever the sort.
            if a.preference != b.preference { return a.preference > b.preference }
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

extension Preferences {
    /// The source filters plus the older quality cap and CAM toggle.
    func allows(_ traits: StreamTraits) -> Bool {
        if hideLowQualitySources, traits.isLowQualitySource { return false }
        if maxQuality > 0, traits.quality.rawValue > maxQuality { return false }
        return sourceFilters.allows(traits)
    }

    /// How many filters are narrowing the list, for badges.
    var activeSourceFilterCount: Int {
        sourceFilters.activeCount + (maxQuality > 0 ? 1 : 0)
    }

    var ratingOrderFull: [RatingSource] {
        ratingOrder + RatingSource.allCases.filter { !ratingOrder.contains($0) }
    }
}

/// Filters read off each release name, like the Flutter app's source filters.
struct SourceFilters: Codable, Equatable {
    /// Lowest quality to show (0 = any), `StreamQuality.rawValue`.
    var minQuality = 0
    /// Codecs to keep ("AVC", "HEVC", "AV1"); empty keeps all. Releases that name no codec are kept.
    var codecs: Set<String> = []
    var dynamicRange: DynamicRangeFilter = .any
    /// Gigabytes, 0 = no limit.
    var minSizeGB: Double = 0
    var maxSizeGB: Double = 0
    /// Without it, sources that don't state a size stay when size limits are set.
    var hideUnknownSize = false
    /// Words or tags in the release name that move a source up the list (more matches, higher).
    var preferredTags: [String] = []
    /// Words or tags in the release name that hide a source.
    var ignoredTags: [String] = []

    struct CodecChoice: Hashable, Identifiable { let id: String; let title: String }
    static let codecChoices = [CodecChoice(id: "AVC", title: "H.264 (x264)"), CodecChoice(id: "HEVC", title: "H.265 (x265, HEVC)"),
                               CodecChoice(id: "AV1", title: "AV1")]
    static let sizeSteps: [Double] = [0.5, 1, 2, 3, 4, 6, 8, 10, 15, 20, 30, 40, 60, 80]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SourceFilters()
        minQuality = (try? c.decodeIfPresent(Int.self, forKey: .minQuality)) ?? d.minQuality
        codecs = (try? c.decodeIfPresent(Set<String>.self, forKey: .codecs)) ?? d.codecs
        dynamicRange = (try? c.decodeIfPresent(DynamicRangeFilter.self, forKey: .dynamicRange)) ?? d.dynamicRange
        minSizeGB = (try? c.decodeIfPresent(Double.self, forKey: .minSizeGB)) ?? d.minSizeGB
        maxSizeGB = (try? c.decodeIfPresent(Double.self, forKey: .maxSizeGB)) ?? d.maxSizeGB
        hideUnknownSize = (try? c.decodeIfPresent(Bool.self, forKey: .hideUnknownSize)) ?? d.hideUnknownSize
        preferredTags = (try? c.decodeIfPresent([String].self, forKey: .preferredTags)) ?? d.preferredTags
        ignoredTags = (try? c.decodeIfPresent([String].self, forKey: .ignoredTags)) ?? d.ignoredTags
    }

    func allows(_ t: StreamTraits) -> Bool {
        if minQuality > 0, t.quality != .unknown, t.quality.rawValue < minQuality { return false }
        if !codecs.isEmpty, let codec = t.codec, !codecs.contains(codec) { return false }
        switch dynamicRange {
        case .any: break
        case .sdrOnly: if !t.hdr.isEmpty { return false }
        case .hdrOnly: if t.hdr.isEmpty { return false }
        }
        if minSizeGB > 0 || maxSizeGB > 0 {
            guard let bytes = t.sizeBytes, bytes > 0 else { return !hideUnknownSize }
            let gb = Double(bytes) / 1_073_741_824
            if minSizeGB > 0, gb < minSizeGB { return false }
            if maxSizeGB > 0, gb > maxSizeGB { return false }
        }
        return true
    }

    var activeCount: Int {
        [minQuality > 0, !codecs.isEmpty, dynamicRange != .any, minSizeGB > 0 || maxSizeGB > 0, !ignoredTags.isEmpty]
            .filter { $0 }.count
    }

    static func sizeLabel(_ gb: Double) -> String {
        gb < 1 ? "\(Int(gb * 1000)) MB" : (gb == gb.rounded() ? "\(Int(gb)) GB" : String(format: "%.1f GB", gb))
    }
}

enum DynamicRangeFilter: String, Codable, CaseIterable, Identifiable {
    case any, sdrOnly, hdrOnly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .any: return "SDR and HDR"
        case .sdrOnly: return "SDR Only"
        case .hdrOnly: return "HDR Only"
        }
    }
}

/// What Play does on a title page.
/// A screen that can be pinned to Home's toolbar for one-tap access.
enum QuickAccess: String, Codable, CaseIterable, Identifiable {
    case clips, liveTV, youTube, stremioTV, nextupTV, watch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clips: return "Clips"
        case .liveTV: return "Live TV"
        case .youTube: return "YouTube"
        case .stremioTV: return "Stremio TV"
        case .nextupTV: return "Nextup TV"
        case .watch: return "Watch"
        }
    }

    var subtitle: String {
        switch self {
        case .clips: return "Short scenes, featurettes and trailers"
        case .liveTV: return "Your M3U and Xtream playlists"
        case .youTube: return "Search and watch videos"
        case .stremioTV: return "Your addon catalogs as channels"
        case .nextupTV: return "Channels made from keywords"
        case .watch: return "Everything above in one list"
        }
    }

    var symbol: String {
        switch self {
        case .clips: return "play.rectangle.on.rectangle"
        case .liveTV: return "tv"
        case .youTube: return "play.rectangle"
        case .stremioTV: return "dot.radiowaves.left.and.right"
        case .nextupTV: return "sparkles.tv"
        case .watch: return "play.tv"
        }
    }
}

enum PlayMode: String, Codable, CaseIterable, Identifiable {
    case ask, automatic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ask: return "Choose a Source"
        case .automatic: return "Play Best Source"
        }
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
