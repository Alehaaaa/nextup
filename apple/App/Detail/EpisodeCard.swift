import SwiftUI
import NextupKit

/// A landscape card in the episode rail: still with progress, "E1 · Title", air date or runtime, and the synopsis.
struct EpisodeCard: View {
    let episode: Episode
    var progress: Double?
    var watched: Bool
    /// Hide Spoilers: blur the still, title and synopsis of an episode not watched yet.
    var hidesSpoilers = false
    var width: CGFloat
    var download: DownloadRecord? = nil
    /// "S1 · E2" instead of "E2", for rails that mix seasons.
    var showsSeason = false

    private var isUpcoming: Bool { episode.airDate.map { $0 > Date() } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkImage(url: episode.stillURL)
                .frame(width: width, height: width * 9 / 16)
                .spoilerBlur(hidesSpoilers, radius: 24, opaque: true)
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0, !watched {
                        ProgressView(value: progress)
                            .padding(.horizontal, 10).padding(.bottom, 10)
                    }
                }
                .overlay {
                    if let download, download.state != .finished {
                        DownloadSweep(fraction: download.fraction, status: download.sweepStatus, compact: true)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if download?.state == .finished {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.5))
                            .padding(8)
                            .accessibilityLabel("Downloaded")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if watched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .tint)
                            .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .opacity(isUpcoming ? 0.55 : 1)
            HStack(spacing: 0) {
                Text(showsSeason ? "S\(episode.season) · E\(episode.number)  ·  " : "E\(episode.number)  ·  ").foregroundStyle(.secondary)
                Text(episode.title).fontWeight(.semibold).spoilerBlur(hidesSpoilers)
            }
            .font(.subheadline)
            .lineLimit(1)
            Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if !episode.overview.isEmpty {
                Text(episode.overview)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .spoilerBlur(hidesSpoilers)
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var meta: String {
        var parts: [String] = []
        if let date = episode.airDate {
            parts.append(isUpcoming ? "Airs " + date.formatted(date: .abbreviated, time: .omitted)
                                    : date.formatted(date: .abbreviated, time: .omitted))
        }
        if let runtime = Format.runtime(episode.runtimeMinutes) { parts.append(runtime) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}
