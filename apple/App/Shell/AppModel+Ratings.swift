import Foundation
import NextupKit

extension AppModel {
    var omdb: OMDbClient {
        let secrets = self.secrets
        return OMDbClient { secrets.string(for: SecretKey.omdbKey) }
    }

    /// Whether any service beyond TMDB can supply scores.
    var hasRatingProvider: Bool { omdb.isConfigured || mdblist.isConfigured }

    /// The title's scores from OMDb and MDBList, in the user's order, without the ones switched off.
    /// Cached per title (see `RatingsStore`), so opening the page again costs nothing.
    func ratings(for item: MediaItem) async -> [Rating] {
        let all = await RatingsStore.shared.ratings(for: item, omdb: omdb, mdblist: mdblist)
        let enabled = Set(RatingSource.allCases).subtracting(preferences.hiddenRatings)
        return RatingsStore.arrange(all, order: preferences.ratingOrderFull, enabled: enabled)
    }

    /// Settings → Clear Cache: TMDB, addon, rating and other saved answers, plus artwork.
    func clearCaches() async {
        await ResponseCache.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        Log.info("Caches cleared", "cache")
    }

    func cacheSize() async -> Int64 {
        await ResponseCache.shared.size() + Int64(URLCache.shared.currentDiskUsage)
    }
}
