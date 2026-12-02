import SwiftUI
import NextupKit

/// Clips, live TV and channels in one place, like the Flutter app's Watch hub. Opens from Home.
struct WatchHubView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                feed("Clips", "Short scenes, featurettes and trailers", "play.rectangle.on.rectangle", .purple) { ReelsView() }
                feed("Live TV", liveSubtitle, "tv", .blue) { IPTVView() }
                feed("YouTube", "Search and watch videos", "play.rectangle", .red) { YouTubeView() }
            }
            Section {
                feed("Stremio TV", "Your addon catalogs as channels, always on", "dot.radiowaves.left.and.right", .green) { StremioTVView() }
                feed("Nextup TV", "Channels made from keywords, playing at random", "sparkles.tv", .orange) { KeywordTVView() }
            } footer: {
                Text("Channels pick what plays for you. Stremio TV changes title every \(model.preferences.channelSlotMinutes) minutes.")
            }
        }
        .navigationTitle("Watch")
    }

    private var liveSubtitle: String {
        let count = model.preferences.iptvPlaylists.count
        return count == 0 ? "Add an M3U or Xtream playlist" : "\(count) playlist\(count == 1 ? "" : "s")"
    }

    private func feed<Destination: View>(_ title: String, _ subtitle: String, _ icon: String, _ tint: Color,
                                         @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: icon).foregroundStyle(tint)
            }
            .padding(.vertical, 4)
        }
    }
}

/// Shared "tuning in" state for channel screens: a spinner while a title resolves, an alert when it can't.
@MainActor
@Observable
final class Tuner {
    var working: String?
    var failure: String?

    func tune(_ id: String, _ work: @escaping @MainActor () async throws -> PlaybackRequest?, play: PlayAction?) {
        guard working == nil else { return }
        working = id
        Task { @MainActor in
            defer { working = nil }
            do {
                if let request = try await work() { play?.callAsFunction(request) }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

extension View {
    func tunerAlert(_ tuner: Tuner, title: String = "Couldn't Tune In") -> some View {
        alert(title, isPresented: Binding(get: { tuner.failure != nil }, set: { if !$0 { tuner.failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(tuner.failure ?? "")
        }
    }
}
