import SwiftUI
import NextupKit

extension AppModel {
    /// A title's trailer for the app's player, as a clip: YouTube through YouTubeKit when TMDB
    /// names one (HD video with its audio), else IMDb's own file.
    func trailerRequest(item: MediaItem, youTubeKey: String?, imdbID: String?) async -> PlaybackRequest? {
        let title = "\(item.title) Trailer"
        if let key = youTubeKey, let request = await YouTubePlayback.request(videoID: key, item: item, title: title) {
            return request
        }
        if let imdbID, let stream = await IMDbTrailer.resolve(imdbID: imdbID) {
            return PlaybackRequest(url: stream.url, item: item, sourceLabel: title, clip: true)
        }
        return nil
    }
}
