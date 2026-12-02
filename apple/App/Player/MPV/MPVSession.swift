import SwiftUI
import NextupKit
#if os(iOS)
import AVFoundation
#endif

/// One viewing session in mpv, which can run through several episodes: resume and progress, Trakt,
/// subtitles, Skip Intro, Up Next, and (on iPhone and iPad) Picture in Picture and AirPlay.
@MainActor
@Observable
final class MPVSession {
    let player = MPVPlayer()
    private(set) var request: PlaybackRequest

    // Subtitles from addons (OpenSubtitles v3 and friends), added to mpv as tracks.
    private(set) var subtitleTracks: [SubtitleTrack] = []
    private(set) var addedSubtitleID: String?
    var subtitleDelay: Double = 0 { didSet { player.setSubtitleDelay(subtitleDelay) } }
    private(set) var controlsVisible = true

    /// The intro being played right now, if any: shows "Skip Intro".
    private(set) var activeIntro: SkipSegment?
    private(set) var nextEpisode: Episode?
    /// Up Next is on screen, counting down to `nextEpisode`.
    private(set) var upNextVisible = false
    private(set) var countdown = 0
    private(set) var isAdvancing = false
    /// Opening, Intro, Episode and Credits, for files without chapters of their own.
    private(set) var segmentChapters: [MPVPlayer.Chapter] = []
    var chapters: [MPVPlayer.Chapter] { player.chapters.isEmpty ? segmentChapters : player.chapters }

    #if os(iOS)
    let pictureInPicture: PictureInPicture
    let airPlay: AirPlayHandoff
    #endif

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var segments = SkipSegments.empty
    @ObservationIgnored private var skippedIntros: Set<Double> = []
    @ObservationIgnored private var upNextDismissed = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastSaved: Double = 0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []

    /// Without credits data, Up Next appears this long before the end.
    static let upNextLeadTime: Double = 35

    init(request: PlaybackRequest, model: AppModel) {
        self.request = request
        self.model = model
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        try? AVAudioSession.sharedInstance().setActive(true)
        pictureInPicture = PictureInPicture(player: player)
        airPlay = AirPlayHandoff(player: player, url: request.url)
        player.onPauseChange = { [weak pictureInPicture] _ in pictureInPicture?.invalidate() }
        observeApp()
        #endif
        player.onEnd = { [weak self] in self?.itemEnded() }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        start(request)
        showControls()
    }

    private func start(_ request: PlaybackRequest) {
        self.request = request
        activeIntro = nil
        nextEpisode = nil
        upNextVisible = false
        upNextDismissed = false
        segments = .empty
        segmentChapters = []
        skippedIntros = []
        started = false
        lastSaved = 0
        subtitleTracks = []
        addedSubtitleID = nil
        #if os(iOS)
        airPlay.url = request.url
        #endif
        let resume = model.progress.position(for: request.playbackKey) ?? 0
        Log.info("Play \(request.displayTitle) · source \(request.sourceLabel ?? "-") · \(Log.redact(request.url))", "player")
        player.load(request.url, startAt: resume > 15 ? resume : 0)
        Task { await loadSubtitles() }
    }

    // MARK: Controls (on the TV while AirPlay plays there)

    var position: Double {
        #if os(iOS)
        if airPlay.isActive { return airPlay.position }
        #endif
        return player.position
    }

    var duration: Double {
        #if os(iOS)
        if airPlay.isActive { return airPlay.duration }
        #endif
        return player.duration
    }

    var isPaused: Bool {
        #if os(iOS)
        if airPlay.isActive { return airPlay.isPaused }
        #endif
        return player.isPaused
    }

    func togglePause() {
        #if os(iOS)
        if airPlay.isActive { airPlay.togglePause(); showControls(); return }
        #endif
        player.togglePause()
        showControls()
    }

    func play() {
        #if os(iOS)
        if airPlay.isActive { if airPlay.isPaused { airPlay.togglePause() }; return }
        #endif
        player.play()
    }

    func pause() {
        #if os(iOS)
        if airPlay.isActive { if !airPlay.isPaused { airPlay.togglePause() }; return }
        #endif
        player.pause()
    }

    func seek(to seconds: Double) {
        #if os(iOS)
        if airPlay.isActive { airPlay.seek(to: seconds); return }
        #endif
        player.seek(to: seconds)
    }

    func skip(_ seconds: Double) {
        seek(to: position + seconds)
        showControls()
    }

    func showControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, !self.isPaused else { return }
            self.controlsVisible = false
        }
    }

    func toggleControls() {
        if controlsVisible { hideTask?.cancel(); controlsVisible = false } else { showControls() }
    }

    // MARK: Ticks: progress, Trakt, Skip Intro, Up Next

    private func tick() {
        guard player.isLoaded, !isAdvancing else { return }
        if !started {
            started = true
            scrobble(.start)
            Task { await prepareEpisodeExtras() }
            #if os(iOS)
            airPlay.refresh()
            #endif
        }
        save(force: false)

        let position = self.position
        let prefs = model.preferences
        activeIntro = prefs.showSkipIntro || prefs.autoSkipIntro
            ? segments.intros.first { $0.contains(position) && !skippedIntros.contains($0.start) && $0.end - position > 2 }
            : nil
        if prefs.autoSkipIntro, activeIntro != nil { skipIntro() }

        guard nextEpisode != nil, !upNextDismissed, duration > 0 else { return }
        let creditsStart = segments.outros.first?.start ?? max(0, duration - Self.upNextLeadTime)
        if position >= creditsStart, !upNextVisible {
            showUpNext()
        } else if position < creditsStart - 1, upNextVisible {
            hideUpNext()  // Seeked back out of the credits.
        }
    }

    /// Intro and credits times and the next episode, for shows.
    private func prepareEpisodeExtras() async {
        guard request.item.kind == .series, let season = request.season, let episode = request.episode else { return }
        let item = request.item, key = request.playbackKey
        async let next = model.nextEpisode(after: item, season: season, episode: episode)
        if let imdb = item.imdbID {
            let fetched = await SkipSegmentsClient().fetch(imdbID: imdb, season: season, episode: episode, duration: player.duration)
            if request.playbackKey == key {
                segments = fetched
                var marks: [MPVPlayer.Chapter] = []
                if let intro = fetched.intros.first {
                    if intro.start > 5 { marks.append(.init(title: "Opening", time: 0)) }
                    marks.append(.init(title: "Intro", time: intro.start))
                    marks.append(.init(title: "Episode", time: intro.end))
                }
                if let credits = fetched.outros.first { marks.append(.init(title: "Credits", time: credits.start)) }
                segmentChapters = marks
            }
        }
        let found = await next
        if request.playbackKey == key { nextEpisode = found }
    }

    func skipIntro() {
        guard let intro = activeIntro else { return }
        skippedIntros.insert(intro.start)
        activeIntro = nil
        seek(to: intro.end)
    }

    private func showUpNext() {
        upNextVisible = true
        countdownTask?.cancel()
        // With autoplay off the card stays up with a Play button and no countdown.
        guard model.preferences.autoplayNextEpisode else { countdown = 0; return }
        countdown = max(3, model.preferences.upNextCountdown)
        countdownTask = Task { [weak self] in
            while let self, self.countdown > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                if !self.isPaused { self.countdown -= 1 }
            }
            guard let self, !Task.isCancelled else { return }
            await self.playNext()
        }
    }

    private func hideUpNext() {
        upNextVisible = false
        countdownTask?.cancel()
        countdownTask = nil
    }

    /// "Watch Credits".
    func dismissUpNext() {
        upNextDismissed = true
        hideUpNext()
    }

    private func itemEnded() {
        if nextEpisode != nil, !upNextDismissed, model.preferences.autoplayNextEpisode {
            Task { await playNext() }
        }
    }

    func playNext() async {
        guard let next = nextEpisode, !isAdvancing else { return }
        isAdvancing = true
        hideUpNext()
        defer { isAdvancing = false }
        let finishing = request
        if duration > 0 {
            model.record(WatchProgress(item: finishing.item, season: finishing.season, episode: finishing.episode,
                                       episodeTitle: finishing.episodeTitle, position: duration, duration: duration))
        }
        if started { scrobble(.stop, progress: 100) }
        do {
            start(try await model.playbackRequest(for: finishing.item, episode: next))
        } catch {
            Log.error("Next episode: \(Log.describe(error))", "player")
        }
    }

    // MARK: Progress and Trakt

    func save(force: Bool) {
        let position = self.position, duration = self.duration
        guard duration > 0, position > 5, force || abs(position - lastSaved) >= 10 else { return }
        lastSaved = position
        model.record(WatchProgress(item: request.item, season: request.season, episode: request.episode,
                                   episodeTitle: request.episodeTitle, position: position, duration: duration))
    }

    private func scrobble(_ action: TraktClient.ScrobbleAction, progress override: Double? = nil) {
        // Live channels and unmatched cloud files have no ids Trakt could know them by.
        guard model.trakt.isSignedIn, request.item.imdbID != nil || request.item.tmdbID != nil else { return }
        let trakt = model.trakt
        let item = request.item
        let episode = request.season.flatMap { s in request.episode.map { (season: s, number: $0) } }
        let progress = override ?? (duration > 0 ? position / duration * 100 : 0)
        Task.detached {
            try? await trakt.scrobble(action, item: item, episode: episode, progress: progress)
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        save(force: true)
        if started { scrobble(.stop) }
        tickTimer?.invalidate()
        hideTask?.cancel()
        countdownTask?.cancel()
        appObservers.forEach(NotificationCenter.default.removeObserver)
        appObservers = []
        #if os(iOS)
        airPlay.stop()
        pictureInPicture.invalidateController()
        #endif
        Log.info("Closed at \(Int(position)) of \(Int(duration)) s", "player")
        player.shutdown()
    }

    // MARK: Subtitles

    private func loadSubtitles() async {
        guard let imdb = request.item.imdbID else { return }
        let key = request.playbackKey
        let id = AddonClient.videoID(imdbID: imdb, season: request.season, episode: request.episode)
        let found = await model.addonClient.subtitles(from: model.addons, type: request.item.kind.stremioType, id: id)
        guard request.playbackKey == key else { return }
        let preferred = model.preferences.subtitleLanguage
        subtitleTracks = found.sorted { a, b in
            let pa = SubtitleTrack.matches(a.lang, preferred: preferred), pb = SubtitleTrack.matches(b.lang, preferred: preferred)
            return pa != pb ? pa : a.languageName < b.languageName
        }
        Log.info("\(found.count) subtitles for \(id)", "subtitles")
        // The file's own subtitles in the preferred language win; otherwise add a downloaded one.
        guard !preferred.isEmpty, let first = subtitleTracks.first(where: { SubtitleTrack.matches($0.lang, preferred: preferred) }) else { return }
        for _ in 0..<20 where !player.isLoaded { try? await Task.sleep(nanoseconds: 500_000_000) }
        guard request.playbackKey == key else { return }
        let embedded = player.tracks.contains { $0.kind == .sub && $0.title.hasPrefix(SubtitleTrack.languageName(preferred)) }
        if !embedded { add(first) }
    }

    func add(_ track: SubtitleTrack) {
        addedSubtitleID = track.id
        player.addSubtitle(track.url, title: "\(track.languageName) · \(track.source)", language: track.lang)
    }

    // MARK: Background

    #if os(iOS)
    /// iOS allows no GPU work in the background: drawing stops (and playback pauses) unless Picture in
    /// Picture is up, which draws on the CPU.
    private func observeApp() {
        let center = NotificationCenter.default
        appObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.pictureInPicture.isActive else { return }
                    if !self.airPlay.isActive { self.player.pause() }
                    self.player.renderer?.suspend(true)
                }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.player.renderer?.suspend(false)
                    if !self.pictureInPicture.isActive { self.player.renderer?.setMode(.gpu) }
                }
            },
        ]
    }
    #endif
}
