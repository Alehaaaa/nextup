import SwiftUI
import NextupKit
#if os(iOS)
import AVFoundation
#endif

/// The player: mpv's picture with system controls on Liquid Glass. Close, AirPlay, Picture in Picture
/// and options at the top; skip back, play/pause and skip forward in the centre; title and scrubber
/// at the bottom. Skip Intro, Up Next and registered overlays (such as X-Ray) float above.
struct MPVPlayerScreen: View {
    let session: MPVSession
    let onClose: () -> Void
    @State private var scrubbing: Double?

    private var player: MPVPlayer { session.player }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            video
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { session.toggleControls() }
            if player.isBuffering && player.failure == nil && !onTV {
                ProgressView().controlSize(.large).tint(.white)
            }
            if let failure = player.failure {
                ContentUnavailableView {
                    Label("Can't Play", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Close") { onClose() }.buttonStyle(.glass)
                }
            }
            ForEach(PlayerOverlays.registered, id: \.id) { overlay in
                overlay.view(context)
            }
            controls
                .opacity(session.controlsVisible ? 1 : 0)
                .allowsHitTesting(session.controlsVisible)
                .animation(.easeInOut(duration: 0.25), value: session.controlsVisible)
            SkipAndUpNext(session: session)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.bottom, session.controlsVisible ? 72 : 0)
                .animation(.smooth, value: session.controlsVisible)
        }
        .preferredColorScheme(.dark)
        #if os(iOS)
        .statusBarHidden(!session.controlsVisible)
        .persistentSystemOverlays(.hidden)
        #else
        .onContinuousHover { _ in session.showControls() }
        .onKeyPress(.leftArrow) { session.skip(-10); return .handled }
        .onKeyPress(.rightArrow) { session.skip(10); return .handled }
        #endif
    }

    private var context: PlayerOverlayContext {
        PlayerOverlayContext(request: session.request, position: session.position, duration: session.duration,
                             isPaused: session.isPaused, controlsVisible: session.controlsVisible,
                             subtitleCue: player.subtitleCue,
                             play: { session.play() }, pause: { session.pause() }, seek: { session.seek(to: $0) })
    }

    private var onTV: Bool {
        #if os(iOS)
        session.airPlay.isActive
        #else
        false
        #endif
    }

    @ViewBuilder
    private var video: some View {
        #if os(iOS)
        if session.airPlay.isActive {
            ContentUnavailableView("Playing on \(session.airPlay.routeName ?? "TV")", systemImage: "airplay.video",
                                   description: Text(session.request.displayTitle))
        } else if let renderer = player.renderer {
            MPVVideoView(layer: renderer.displayLayer)
        }
        #else
        MPVVideoView(layer: player.layer)
        #endif
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("Close", systemImage: "xmark") { onClose() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                #if os(iOS)
                AirPlayButton()
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                if session.pictureInPicture.isPossible {
                    Button("Picture in Picture", systemImage: "pip.enter") { session.pictureInPicture.start() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                }
                #endif
                MPVOptionsMenu(session: session)
            }
            .padding(.horizontal)
            .padding(.top, 8)

            Spacer()

            GlassEffectContainer(spacing: 28) {
                HStack(spacing: 28) {
                    Button("Back 10 Seconds", systemImage: "gobackward.10") { session.skip(-10) }
                        .labelStyle(.iconOnly)
                        .font(.title)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                    Button(session.isPaused ? "Play" : "Pause", systemImage: session.isPaused ? "play.fill" : "pause.fill") {
                        session.togglePause()
                    }
                    .labelStyle(.iconOnly)
                    .font(.largeTitle)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.extraLarge)
                    .keyboardShortcut(.space, modifiers: [])
                    Button("Forward 10 Seconds", systemImage: "goforward.10") { session.skip(10) }
                        .labelStyle(.iconOnly)
                        .font(.title)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                }
            }

            Spacer()

            VStack(alignment: .leading, spacing: 8) {
                Text(session.request.displayTitle).font(.headline).lineLimit(1)
                HStack(spacing: 12) {
                    Text(MPVOptionsMenu.clock(scrubbing ?? session.position)).monospacedDigit()
                    Slider(value: Binding(get: { scrubbing ?? session.position },
                                          set: { scrubbing = $0; session.showControls() }),
                           in: 0...max(session.duration, 1), onEditingChanged: { editing in
                        if !editing, let target = scrubbing {
                            session.seek(to: target)
                            scrubbing = nil
                        }
                    })
                    Text("-" + MPVOptionsMenu.clock(max(0, session.duration - (scrubbing ?? session.position)))).monospacedDigit()
                }
                .font(.caption)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .foregroundStyle(.white)
    }
}

/// Skip Intro and Up Next, with system glass buttons.
private struct SkipAndUpNext: View {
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
            Label("Options", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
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

#if os(iOS)
/// Hosts the renderer's display layer, sized to the view.
struct MPVVideoView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> HostView { HostView(videoLayer: layer) }
    func updateUIView(_ view: HostView, context: Context) {}

    final class HostView: UIView {
        let videoLayer: AVSampleBufferDisplayLayer
        init(videoLayer: AVSampleBufferDisplayLayer) {
            self.videoLayer = videoLayer
            super.init(frame: .zero)
            backgroundColor = .black
            videoLayer.removeFromSuperlayer()
            layer.addSublayer(videoLayer)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.frame = bounds
            CATransaction.commit()
        }
    }
}
#else
struct MPVVideoView: NSViewRepresentable {
    let layer: MPVMetalLayer

    func makeNSView(context: Context) -> HostView { HostView(videoLayer: layer) }
    func updateNSView(_ view: HostView, context: Context) {}

    final class HostView: NSView {
        let videoLayer: MPVMetalLayer
        init(videoLayer: MPVMetalLayer) {
            self.videoLayer = videoLayer
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            videoLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            videoLayer.framebufferOnly = true
            layer?.addSublayer(videoLayer)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.frame = bounds
            CATransaction.commit()
        }
    }
}
#endif
