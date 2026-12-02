import SwiftUI
import NextupKit

/// Skip Intro and Up Next, with system glass buttons.
struct SkipAndUpNext: View {
    let session: MPVSession

    var body: some View {
        Group {
            if session.upNextVisible, let next = session.nextEpisode {
                UpNextCard(episode: next, countdown: session.countdown,
                           play: { Task { await session.playNext() } },
                           dismiss: { session.dismissUpNext() })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if session.activeIntro != nil {
                Button("Skip Intro") { session.skipIntro() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .transition(.opacity)
            } else if session.isAdvancing {
                ProgressView("Loading next episode…")
                    .padding()
                    .glassEffect(.regular, in: .rect(cornerRadius: 16))
            }
        }
        .animation(.smooth, value: session.upNextVisible)
        .animation(.smooth, value: session.activeIntro)
        .padding(24)
    }
}

private struct UpNextCard: View {
    let episode: Episode
    let countdown: Int
    let play: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ArtworkImage(url: episode.stillURL)
                .frame(width: 128, height: 72)
                .clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(countdown > 0 ? "Up Next in \(countdown)" : "Up Next").font(.caption).foregroundStyle(.secondary)
                Text(episode.code).font(.caption.weight(.semibold))
                Text(episode.title).font(.headline).lineLimit(1)
                HStack {
                    Button("Play Now", systemImage: "play.fill", action: play)
                        .buttonStyle(.glassProminent)
                    Button("Watch Credits", action: dismiss)
                        .buttonStyle(.glass)
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .frame(maxWidth: 460)
    }
}
