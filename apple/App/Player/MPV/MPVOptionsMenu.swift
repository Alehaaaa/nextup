import SwiftUI
import NextupKit

/// Audio, subtitles (the file's own and downloaded), timing, speed and chapters in one system menu.
struct MPVOptionsMenu: View {
    let session: MPVSession

    var body: some View {
        let player = session.player
        Menu {
            let audio = player.tracks.filter { $0.kind == .audio }
            if audio.count > 1 {
                Menu("Audio", systemImage: "waveform") {
                    ForEach(audio) { track in
                        Button { player.select(track, kind: .audio) } label: { row(track.title, track.selected) }
                    }
                }
            }
            Menu("Subtitles", systemImage: "captions.bubble") {
                let subs = player.tracks.filter { $0.kind == .sub }
                Button { player.select(nil, kind: .sub) } label: { row("Off", !subs.contains(where: \.selected)) }
                ForEach(subs) { track in
                    Button { player.select(track, kind: .sub) } label: { row(track.title, track.selected) }
                }
                if !session.subtitleTracks.isEmpty {
                    Menu("Download Subtitles", systemImage: "arrow.down.circle") {
                        ForEach(session.subtitleTracks.map(\.lang).uniquedInOrder(), id: \.self) { code in
                            let tracks = session.subtitleTracks.filter { $0.lang == code }
                            Menu("\(SubtitleTrack.languageName(code)) (\(tracks.count))") {
                                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                                    Button { session.add(track) } label: { row("\(track.source) \(index + 1)", session.addedSubtitleID == track.id) }
                                }
                            }
                        }
                    }
                }
            }
            Menu("Subtitle Timing", systemImage: "timer") {
                ForEach([-1.0, -0.5, -0.1, 0.1, 0.5, 1.0], id: \.self) { step in
                    Button(String(format: step < 0 ? "Earlier by %.1f s" : "Later by %.1f s", abs(step))) { session.subtitleDelay += step }
                }
                Button("Reset") { session.subtitleDelay = 0 }.disabled(session.subtitleDelay == 0)
            }
            Menu("Playback Speed", systemImage: "gauge.with.dots.needle.67percent") {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { value in
                    Button { player.setSpeed(value) } label: { row(value == 1 ? "Normal" : String(format: "%gx", value), player.speed == value) }
                }
            }
            Button { withAnimation { player.fillsScreen.toggle() } } label: {
                Label(player.fillsScreen ? "Fit to Screen" : "Zoom to Fill",
                      systemImage: player.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            if !session.chapters.isEmpty {
                Menu("Chapters", systemImage: "list.bullet.rectangle") {
                    let current = session.chapters.last { $0.time <= session.position + 0.5 }
                    ForEach(session.chapters) { chapter in
                        Button { session.seek(to: chapter.time) } label: {
                            row("\(chapter.title)  \(Self.clock(chapter.time))", chapter == current)
                        }
                    }
                }
            }
            Section {
                ForEach(ExternalPlayer.options(for: session.request.url).filter { $0.name != "Browser" }) { option in
                    Link(destination: option.url) { Label("Open in \(option.name)", systemImage: "arrow.up.forward.app") }
                }
                Button("Copy Stream Link", systemImage: "link") { Clipboard.copy(session.request.url.absoluteString) }
            }
        } label: {
            PlayerGlyph(symbol: "ellipsis")
        }
        .accessibilityLabel("Options")
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    @ViewBuilder
    private func row(_ title: String, _ on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
