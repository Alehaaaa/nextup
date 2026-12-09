import Foundation
import NextupKit

/// Finding a title's sources (addons, then providers) and turning one into a playable URL.
extension AppModel {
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
        if let s = target.season, let e = target.episode { keyword += " " + Episode.formatCode(season: s, episode: e) }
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
}
