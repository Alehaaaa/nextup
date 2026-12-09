import Foundation
import NextupKit

/// A tracker whose watchlist the bookmark keeps in step with this device's.
enum WatchlistService: String, CaseIterable, Hashable {
    case trakt, simkl, mdblist

    var title: String {
        switch self {
        case .trakt: return "Trakt"
        case .simkl: return "Simkl"
        case .mdblist: return "MDBList"
        }
    }
}

/// One watchlist across services: a title on this device's list, Trakt's watchlist, Simkl's
/// Plan to Watch or MDBList's watchlist shows as bookmarked, and the bookmark adds it to or
/// removes it from every connected one.
extension AppModel {
    var connectedWatchlistServices: [WatchlistService] {
        var services: [WatchlistService] = []
        if trakt.isSignedIn { services.append(.trakt) }
        if simkl.isSignedIn { services.append(.simkl) }
        if mdblist.isConfigured { services.append(.mdblist) }
        return services
    }

    /// The same title, by id, IMDb id, or TMDB id and kind.
    static func sameTitle(_ a: MediaItem, _ b: MediaItem) -> Bool {
        if a.id == b.id { return true }
        if let x = a.imdbID, let y = b.imdbID { return x == y }
        if let x = a.tmdbID, let y = b.tmdbID { return x == y && a.kind == b.kind }
        return false
    }

    func isOnWatchlist(_ item: MediaItem) -> Bool {
        if watchlist.contains(where: { Self.sameTitle($0, item) }) { return true }
        return connectedWatchlistServices.contains { service in
            remoteWatchlists[service]?.contains { Self.sameTitle($0, item) } ?? false
        }
    }

    /// Adds to this device's list and every connected tracker, or removes from all of them.
    func toggleWatchlist(_ item: MediaItem) {
        let adding = !isOnWatchlist(item)
        if adding {
            watchlist.insert(item, at: 0)
        } else {
            watchlist.removeAll { Self.sameTitle($0, item) }
        }
        syncRemoteWatchlists(item, adding: adding)
    }

    /// Sends an add or remove to every connected tracker that needs it.
    func syncRemoteWatchlists(_ item: MediaItem, adding: Bool) {
        guard item.imdbID != nil || item.tmdbID != nil else { return }
        for service in connectedWatchlistServices {
            let listed = remoteWatchlists[service]?.contains { Self.sameTitle($0, item) }
            if adding {
                if listed == true { continue }
                if remoteWatchlists[service] != nil { remoteWatchlists[service]?.insert(item, at: 0) }
            } else {
                // Simkl's remove also clears watch history, so it's only sent for a title known
                // to be on Plan to Watch.
                if listed == false || (service == .simkl && listed != true) { continue }
                remoteWatchlists[service]?.removeAll { Self.sameTitle($0, item) }
            }
            let trakt = self.trakt, simkl = self.simkl, mdblist = self.mdblist
            Task.detached {
                do {
                    switch service {
                    case .trakt: try await trakt.setWatchlist(item, on: adding)
                    case .simkl: try await simkl.setPlanToWatch(item, on: adding)
                    case .mdblist: try await mdblist.setWatchlist(item, on: adding)
                    }
                } catch {
                    Log.error("\(service.title) watchlist \(adding ? "add" : "remove"): \(Log.describe(error))", "trackers")
                }
            }
        }
    }

    /// Loads the trackers' watchlists when they're older than `maxAge` or the accounts changed.
    func refreshRemoteWatchlists(maxAge: TimeInterval = 300) async {
        guard !connectedWatchlistServices.isEmpty else { remoteWatchlists = [:]; return }
        if let loaded = remoteWatchlistsLoaded, loaded.accounts == accountsRevision,
           Date().timeIntervalSince(loaded.at) < maxAge { return }
        _ = await trackerWatchlistsByService()
    }
}
