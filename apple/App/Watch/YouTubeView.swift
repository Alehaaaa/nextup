import SwiftUI
import NextupKit

/// YouTube search and playback inside the app, without an account.
struct YouTubeView: View {
    @AppStorage("nextup.youtube.query") private var lastQuery = ""
    @State private var query = ""
    @State private var videos: [YouTubeVideo] = []
    @State private var searching = false
    @State private var failure: String?
    @State private var opening: String?
    @Environment(\.play) private var play

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: 280, maximum: 420), spacing: 16)] }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(videos) { video in
                    Button { open(video) } label: { VideoCard(video: video, opening: opening == video.id) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { Clipboard.copy(video.watchURL.absoluteString) } label: { Label("Copy Link", systemImage: "link") }
                            Link(destination: video.watchURL) { Label("Open in YouTube", systemImage: "arrow.up.right.square") }
                            ShareLink(item: video.watchURL) { Label("Share", systemImage: "square.and.arrow.up") }
                        }
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical)
        }
        .overlay {
            if searching && videos.isEmpty {
                ProgressView()
            } else if let failure, videos.isEmpty {
                ContentUnavailableView("Couldn't Search YouTube", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else if videos.isEmpty {
                ContentUnavailableView("YouTube", systemImage: "play.rectangle", description: Text("Search for videos, trailers or channels."))
            }
        }
        .searchable(text: $query, prompt: "Search YouTube")
        .onSubmit(of: .search) { Task { await search(query) } }
        .navigationTitle("YouTube")
        .task {
            guard videos.isEmpty, !lastQuery.isEmpty else { return }
            query = lastQuery
            await search(lastQuery)
        }
        .alert("Couldn't Play Video", isPresented: Binding(get: { failure != nil && !videos.isEmpty }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func search(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searching = true
        defer { searching = false }
        do {
            videos = try await YouTubeClient.shared.search(text)
            for video in videos.prefix(3) { YouTubePlayback.prefetch(video.id) }
            lastQuery = text
            failure = nil
        } catch {
            Log.error("YouTube search: \(Log.describe(error))", "youtube")
            videos = []
            failure = error.localizedDescription
        }
    }

    private func open(_ video: YouTubeVideo) {
        guard opening == nil else { return }
        opening = video.id
        Task {
            defer { opening = nil }
            let item = MediaItem(kind: .movie, title: video.title, posterURL: video.thumbnail, backdropURL: video.thumbnail)
            if let request = await YouTubePlayback.request(videoID: video.id, item: item, title: video.channel ?? "YouTube") {
                play?.callAsFunction(request)
            } else {
                failure = "YouTube didn't give a stream for this video. Try another one."
            }
        }
    }
}

private struct VideoCard: View {
    let video: YouTubeVideo
    let opening: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkImage(url: video.thumbnail)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if let duration = video.duration {
                        Text(duration).font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.7), in: .capsule)
                            .foregroundStyle(.white)
                            .padding(8)
                    }
                }
                .overlay { if opening { ProgressView().controlSize(.large) } }
                .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            Text(video.title.readable).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text([video.channel, video.views, video.published].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}
