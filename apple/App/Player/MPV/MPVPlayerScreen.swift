import SwiftUI
import NextupKit
#if os(iOS)
import AVFoundation
#endif

/// Playback with mpv: progress, resume and Trakt-free bookkeeping for one request.
@MainActor
@Observable
final class MPVSession {
    let player = MPVPlayer()
    let request: PlaybackRequest
    private(set) var subtitleTracks: [SubtitleTrack] = []
    private(set) var addedSubtitleID: String?
    var subtitleDelay: Double = 0 { didSet { player.setSubtitleDelay(subtitleDelay) } }
    private(set) var controlsVisible = true

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var saveTimer: Timer?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    init(request: PlaybackRequest, model: AppModel) {
        self.request = request
        self.model = model
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let resume = model.progress.position(for: request.playbackKey) ?? 0
        Log.info("Play \(request.displayTitle) with mpv · source \(request.sourceLabel ?? "-") · \(Log.redact(request.url))", "player")
        player.load(request.url, startAt: resume > 15 ? resume : 0)
        saveTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
        showControls()
        Task { await loadSubtitles() }
    }

    func save() {
        guard player.duration > 0, player.position > 5 else { return }
        model.record(WatchProgress(item: request.item, season: request.season, episode: request.episode,
                                   episodeTitle: request.episodeTitle, position: player.position, duration: player.duration))
    }

    func close() {
        save()
        saveTimer?.invalidate()
        hideTask?.cancel()
        Log.info("Closed mpv at \(Int(player.position)) of \(Int(player.duration)) s", "player")
        player.shutdown()
    }

    private func loadSubtitles() async {
        guard let imdb = request.item.imdbID else { return }
        let id = AddonClient.videoID(imdbID: imdb, season: request.season, episode: request.episode)
        let found = await model.addonClient.subtitles(from: model.addons, type: request.item.kind.stremioType, id: id)
        let preferred = model.preferences.subtitleLanguage
        subtitleTracks = found.sorted { a, b in
            let pa = SubtitleTrack.matches(a.lang, preferred: preferred), pb = SubtitleTrack.matches(b.lang, preferred: preferred)
            return pa != pb ? pa : a.languageName < b.languageName
        }
        // Embedded subtitles in the preferred language win; otherwise add a downloaded one.
        if !preferred.isEmpty, let first = subtitleTracks.first(where: { SubtitleTrack.matches($0.lang, preferred: preferred) }) {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let embedded = player.tracks.contains { $0.kind == .sub && $0.title.hasPrefix(SubtitleTrack.languageName(preferred)) }
            if !embedded { add(first) }
        }
    }

    func add(_ track: SubtitleTrack) {
        addedSubtitleID = track.id
        player.addSubtitle(track.url, title: "\(track.languageName) · \(track.source)", language: track.lang)
    }

    func showControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled, !self.player.isPaused else { return }
            self.controlsVisible = false
        }
    }

    func toggleControls() {
        if controlsVisible { hideTask?.cancel(); controlsVisible = false } else { showControls() }
    }
}

/// Full-screen mpv playback with system controls on Liquid Glass: close, options menu, skip back,
/// play/pause, skip forward and a scrubber.
struct MPVPlayerScreen: View {
    @State private var session: MPVSession
    @State private var scrubbing: Double?
    let onClose: () -> Void

    init(request: PlaybackRequest, model: AppModel, onClose: @escaping () -> Void) {
        _session = State(initialValue: MPVSession(request: request, model: model))
        self.onClose = onClose
    }

    private var player: MPVPlayer { session.player }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MPVVideoView(layer: player.layer).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { session.toggleControls() }
            if player.isBuffering && player.failure == nil {
                ProgressView().controlSize(.large).tint(.white)
            }
            if let failure = player.failure {
                ContentUnavailableView {
                    Label("Can't Play", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Close") { close() }.buttonStyle(.glass)
                }
            }
            controls
                .opacity(session.controlsVisible ? 1 : 0)
                .allowsHitTesting(session.controlsVisible)
                .animation(.easeInOut(duration: 0.25), value: session.controlsVisible)
        }
        .preferredColorScheme(.dark)
        #if os(iOS)
        .statusBarHidden(!session.controlsVisible)
        .persistentSystemOverlays(.hidden)
        #endif
        .onDisappear { session.close() }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("Close", systemImage: "xmark") { close() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                MPVOptionsMenu(session: session)
            }
            .padding(.horizontal)
            .padding(.top, 8)

            Spacer()

            GlassEffectContainer(spacing: 28) {
                HStack(spacing: 28) {
                    Button("Back 10 Seconds", systemImage: "gobackward.10") { player.skip(-10); session.showControls() }
                        .labelStyle(.iconOnly)
                        .font(.title)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                    Button(player.isPaused ? "Play" : "Pause", systemImage: player.isPaused ? "play.fill" : "pause.fill") {
                        player.togglePause()
                        session.showControls()
                    }
                    .labelStyle(.iconOnly)
                    .font(.largeTitle)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.extraLarge)
                    .keyboardShortcut(.space, modifiers: [])
                    Button("Forward 10 Seconds", systemImage: "goforward.10") { player.skip(10); session.showControls() }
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
                    Text(MPVOptionsMenu.clock(scrubbing ?? player.position)).monospacedDigit()
                    Slider(value: Binding(get: { scrubbing ?? player.position },
                                          set: { scrubbing = $0; session.showControls() }),
                           in: 0...max(player.duration, 1), onEditingChanged: { editing in
                        if !editing, let target = scrubbing {
                            player.seek(to: target)
                            scrubbing = nil
                        }
                    })
                    Text("-" + MPVOptionsMenu.clock(max(0, player.duration - (scrubbing ?? player.position)))).monospacedDigit()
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

    private func close() {
        session.close()
        onClose()
    }
}

/// Audio, subtitles (embedded and downloaded), timing, speed and chapters in one system menu.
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
            if !player.chapters.isEmpty {
                Menu("Chapters", systemImage: "list.bullet.rectangle") {
                    ForEach(player.chapters) { chapter in
                        Button("\(chapter.title)  \(Self.clock(chapter.time))") { player.seek(to: chapter.time) }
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

    static func clock(_ seconds: Double) -> String { PlayerOptionsMenu.clock(seconds) }
}

#if os(iOS)
struct MPVVideoView: UIViewRepresentable {
    let layer: MPVMetalLayer

    func makeUIView(context: Context) -> MPVHostView { MPVHostView(videoLayer: layer) }
    func updateUIView(_ view: MPVHostView, context: Context) {}

    final class MPVHostView: UIView {
        let videoLayer: MPVMetalLayer
        init(videoLayer: MPVMetalLayer) {
            self.videoLayer = videoLayer
            super.init(frame: .zero)
            backgroundColor = .black
            videoLayer.contentsScale = UIScreen.main.nativeScale
            videoLayer.framebufferOnly = true
            videoLayer.backgroundColor = UIColor.black.cgColor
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

    func makeNSView(context: Context) -> MPVHostView { MPVHostView(videoLayer: layer) }
    func updateNSView(_ view: MPVHostView, context: Context) {}

    final class MPVHostView: NSView {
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

enum PlayerEngine {
    /// Containers Apple's player can't open; these go straight to mpv.
    static func needsMPV(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["mkv", "avi", "webm", "flv", "wmv", "ts", "m2ts", "rmvb", "ogm", "divx"].contains(ext)
    }
}
