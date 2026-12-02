import SwiftUI
import NextupKit

/// One system menu for what the built-in controls don't offer: subtitles from addons, their timing,
/// chapters, and handing the stream to another app.
struct PlayerOptionsMenu: View {
    let controller: PlayerController
    @Environment(\.openURL) private var openURL

    var body: some View {
        Menu {
            subtitlesMenu
            if controller.selectedSubtitleID != nil { timingMenu }
            if !controller.chapters.isEmpty { chaptersMenu }
            Section {
                ForEach(controller.externalPlayers.filter { $0.name != "Browser" }) { option in
                    Button("Open in \(option.name)", systemImage: "arrow.up.forward.app") { openURL(option.url) }
                }
                Button("Copy Stream Link", systemImage: "link") { Clipboard.copy(controller.request.url.absoluteString) }
            }
        } label: {
            Label("Subtitles and Chapters", systemImage: controller.selectedSubtitleID == nil ? "captions.bubble" : "captions.bubble.fill")
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(width: 30, height: 30)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .simultaneousGesture(TapGesture().onEnded { controller.showControls() })
    }

    /// Off, then one submenu per language with every file found for it.
    @ViewBuilder
    private var subtitlesMenu: some View {
        Menu {
            Button {
                Task { await controller.selectSubtitle(nil) }
            } label: {
                MenuCheck(title: "Off", on: controller.selectedSubtitleID == nil)
            }
            if controller.subtitleTracks.isEmpty {
                Text(controller.request.item.imdbID == nil ? "No subtitles for this source" : "Searching subtitles…")
            }
            ForEach(languages, id: \.self) { code in
                let tracks = controller.subtitleTracks.filter { $0.lang == code }
                Menu {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            Task { await controller.selectSubtitle(track) }
                        } label: {
                            MenuCheck(title: "\(track.source) \(index + 1)", on: controller.selectedSubtitleID == track.id)
                        }
                    }
                } label: {
                    MenuCheck(title: "\(SubtitleTrack.languageName(code)) (\(tracks.count))",
                              on: tracks.contains { $0.id == controller.selectedSubtitleID })
                }
            }
        } label: {
            Label("Subtitles", systemImage: "captions.bubble")
            if let status = controller.subtitleStatus { Text(status) }
        }
    }

    private var languages: [String] { controller.subtitleTracks.map(\.lang).uniquedInOrder() }

    private var timingMenu: some View {
        Menu {
            ForEach([-1.0, -0.5, -0.1], id: \.self) { step in
                Button(String(format: "Earlier by %.1f s", -step)) { controller.subtitleDelay += step }
            }
            Button("Reset") { controller.subtitleDelay = 0 }.disabled(controller.subtitleDelay == 0)
            ForEach([0.1, 0.5, 1.0], id: \.self) { step in
                Button(String(format: "Later by %.1f s", step)) { controller.subtitleDelay += step }
            }
        } label: {
            Label("Subtitle Timing", systemImage: "timer")
            Text(controller.subtitleDelay == 0 ? "In sync" : String(format: "%+.1f s", controller.subtitleDelay))
        }
    }

    private var chaptersMenu: some View {
        Menu {
            let current = controller.currentChapter
            ForEach(controller.chapters) { chapter in
                Button {
                    controller.seek(to: chapter)
                } label: {
                    MenuCheck(title: "\(chapter.title)  \(Self.clock(chapter.time))", on: chapter == current)
                }
            }
        } label: {
            Label("Chapters", systemImage: "list.bullet.rectangle")
            if let current = controller.currentChapter { Text(current.title) }
        }
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The options button, faded in and out with the system controls.
struct PlayerOptionsOverlay: View {
    let controller: PlayerController

    var body: some View {
        PlayerOptionsMenu(controller: controller)
            .padding(8)
            .opacity(controller.controlsVisible ? 1 : 0)
            .allowsHitTesting(controller.controlsVisible)
            .animation(.easeInOut(duration: 0.25), value: controller.controlsVisible)
    }
}

/// The current subtitle line, centred near the bottom of the picture in the system caption style.
struct SubtitleLayer: View {
    let controller: PlayerController

    var body: some View {
        VStack {
            Spacer()
            if let text = controller.subtitleText {
                Text(text)
                    .font(.system(.title3, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 1)
                    .shadow(color: .black.opacity(0.8), radius: 3)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

/// A menu row with a checkmark when selected (an empty symbol name would log warnings).
private struct MenuCheck: View {
    let title: String
    let on: Bool
    var body: some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}
