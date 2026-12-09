import SwiftUI
import NextupKit

extension AppModel {
    /// In the watched history (Trakt's or this device's), finished, or before the episode
    /// Continue Watching is on.
    func isEpisodeWatched(_ item: MediaItem, season: Int, episode: Int) -> Bool {
        if watchedHistory.isEpisodeWatched(item, season: season, episode: episode) { return true }
        guard let entry = continueWatching().first(where: { $0.id == item.id }),
              let s = entry.season, let e = entry.episode else { return false }
        if season != s { return season < s }
        return episode < e || (episode == e && entry.isFinished)
    }

    /// With Hide Spoilers on: true for an episode that is neither watched nor started.
    func hidesSpoilers(_ item: MediaItem, season: Int?, episode: Int?) -> Bool {
        guard preferences.hideSpoilers, let season, let episode else { return false }
        if isEpisodeWatched(item, season: season, episode: episode) { return false }
        return progress.position(for: item.playbackKey(season: season, episode: episode)) == nil
    }
}

extension View {
    /// Blurs an unwatched episode's still, title or synopsis when Hide Spoilers is on.
    func spoilerBlur(_ active: Bool, radius: CGFloat = 6, opaque: Bool = false) -> some View {
        blur(radius: active ? radius : 0, opaque: opaque)
            .accessibilityHidden(active)
            .animation(.default, value: active)
    }
}
