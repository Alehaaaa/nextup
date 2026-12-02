import AVKit
import SwiftUI
import NextupKit

/// Owns the AVPlayer for one viewing session (which can run through several episodes) and reports
/// progress to Continue Watching and Trakt. Also drives Skip Intro and the Up Next popup.
@MainActor
@Observable
final class PlayerController {
    let player: AVPlayer
    private(set) var failure: String?
    private(set) var isReady = false
    /// Called once if the stream cannot be played, so the presenter can offer other players.
    @ObservationIgnored var onFailure: ((String) -> Void)?

    private(set) var request: PlaybackRequest
    /// The intro being played right now, if any: shows "Skip Intro".
    private(set) var activeIntro: SkipSegment?
    /// The episode that follows, once known.
    private(set) var nextEpisode: Episode?
    /// Up Next is on screen, counting down to `nextEpisode`.
    private(set) var upNextVisible = false
    private(set) var countdown = 0
    private(set) var isAdvancing = false

    // Subtitles downloaded from addons (OpenSubtitles and friends), drawn over the video.
    private(set) var subtitleTracks: [SubtitleTrack] = []
    private(set) var selectedSubtitleID: String?
    private(set) var subtitleText: String?
    private(set) var subtitleStatus: String?
    /// Seconds added to every cue; positive shows subtitles later.
    var subtitleDelay: Double = 0 { didSet { updateSubtitle() } }
    /// The file's own chapters, plus Intro and Credits when their times are known.
    private(set) var embeddedChapters: [PlayerChapter] = []
    private(set) var segmentChapters: [PlayerChapter] = []
    var chapters: [PlayerChapter] {
        embeddedChapters.isEmpty ? segmentChapters : embeddedChapters
    }
    /// The options button follows the system controls: shown on tap, hidden while watching.
    private(set) var controlsVisible = true

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var tickObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    /// Failure, stall and error-log notices for the current item, written to the log file.
    @ObservationIgnored private var logObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastSaved: Double = 0
    @ObservationIgnored private var scrobbleStarted = false
    @ObservationIgnored private var segments = SkipSegments.empty
    @ObservationIgnored private var skippedIntros: Set<Double> = []
    @ObservationIgnored private var upNextDismissed = false
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var cues: [SubtitleCue] = []
    @ObservationIgnored private var subtitleObserver: Any?
    @ObservationIgnored private var subtitleLanguage: String?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    /// Without credits data, Up Next appears this long before the end.
    static let upNextLeadTime: Double = 35

    init(request: PlaybackRequest, model: AppModel) {
        self.request = request
        self.model = model
        self.player = AVPlayer()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        tickObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 1), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.save(force: false) }
        }
        subtitleObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateSubtitle() }
        }
        subtitleLanguage = model.preferences.subtitleLanguage.isEmpty ? nil : model.preferences.subtitleLanguage
        load(request)
        showControls()
    }

    private func load(_ request: PlaybackRequest) {
        self.request = request
        isReady = false
        failure = nil
        activeIntro = nil
        nextEpisode = nil
        upNextVisible = false
        upNextDismissed = false
        segments = .empty
        skippedIntros = []
        lastSaved = 0
        scrobbleStarted = false
        subtitleTracks = []
        selectedSubtitleID = nil
        subtitleText = nil
        subtitleStatus = nil
        cues = []
        embeddedChapters = []
        segmentChapters = []

        Log.info("Play \(request.displayTitle) · source \(request.sourceLabel ?? "-") · \(Log.redact(request.url))", "player")
        let item = AVPlayerItem(url: request.url)
        item.preferredForwardBufferDuration = 30
        observeForLog(item)
        #if !os(macOS)
        item.externalMetadata = Self.metadata(for: request)
        #endif
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor in self?.handle(status: status, message: message) }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.itemEnded() }
        }
        player.replaceCurrentItem(with: item)
    }

    /// Title and artwork for the system player's info panel and Now Playing.
    private static func metadata(for request: PlaybackRequest) -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item.copy() as! AVMetadataItem
        }
        var items = [entry(.commonIdentifierTitle, request.displayTitle)]
        if !request.item.overview.isEmpty { items.append(entry(.commonIdentifierDescription, request.item.overview)) }
        return items
    }

    /// Everything AVFoundation reports about the item goes to the log, so a failed or crashing
    /// stream leaves a trail in Files → Nextup → Logs.
    private func observeForLog(_ item: AVPlayerItem) {
        logObservers.forEach(NotificationCenter.default.removeObserver)
        let center = NotificationCenter.default
        logObservers = [
            center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { note in
                Log.error("Stopped before the end: \(Log.describe(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error))", "player")
            },
            center.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { _ in
                Log.info("Stalled (buffering)", "player")
            },
            center.addObserver(forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main) { note in
                guard let entry = (note.object as? AVPlayerItem)?.errorLog()?.events.last else { return }
                Log.error("Error log: \(entry.errorStatusCode) \(entry.errorDomain) \(entry.errorComment ?? "")", "player")
            },
        ]
    }

    private func handle(status: AVPlayerItem.Status, message: String?) {
        switch status {
        case .readyToPlay where !isReady:
            isReady = true
            let tracks = player.currentItem?.tracks.compactMap { $0.assetTrack?.mediaType.rawValue }.joined(separator: ",") ?? ""
            Log.info("Ready · duration \(Int(duration)) s · tracks \(tracks)", "player")
            if let resume = model.progress.position(for: request.playbackKey), resume > 15 {
                player.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
            }
            player.play()
            scrobble(.start)
            Task { await prepareEpisodeExtras() }
            Task { await loadSubtitleList() }
            if let item = player.currentItem { Task { await loadChapters(of: item) } }
        case .failed:
            Log.error("Failed: \(Log.describe(player.currentItem?.error))", "player")
            let text = Self.explain(message, url: request.url)
            failure = text
            onFailure?(text)
            onFailure = nil
        default:
            break
        }
    }

    /// Fetches intro/credits times and the next episode for shows.
    private func prepareEpisodeExtras() async {
        guard request.item.kind == .series, let season = request.season, let episode = request.episode else { return }
        let item = request.item, key = request.playbackKey
        async let next = model.nextEpisode(after: item, season: season, episode: episode)
        if let imdb = item.imdbID {
            let duration = self.duration
            let fetched = await SkipSegmentsClient().fetch(imdbID: imdb, season: season, episode: episode, duration: duration)
            if request.playbackKey == key {
                segments = fetched
                var marks: [PlayerChapter] = []
                if let intro = fetched.intros.first {
                    if intro.start > 5 { marks.append(PlayerChapter(title: "Opening", time: 0)) }
                    marks.append(PlayerChapter(title: "Intro", time: intro.start))
                    marks.append(PlayerChapter(title: "Episode", time: intro.end))
                }
                if let credits = fetched.outros.first { marks.append(PlayerChapter(title: "Credits", time: credits.start)) }
                segmentChapters = marks
            }
        }
        let found = await next
        if request.playbackKey == key { nextEpisode = found }
    }

    private func tick() {
        guard isReady, !isAdvancing else { return }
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
            // Seeked back out of the credits.
            hideUpNext()
        }
    }

    // MARK: Subtitles

    /// Lists subtitles for this title and picks the preferred language, if one is set.
    private func loadSubtitleList() async {
        guard let imdb = request.item.imdbID else { return }
        let key = request.playbackKey
        let type = request.item.kind.stremioType
        let id = AddonClient.videoID(imdbID: imdb, season: request.season, episode: request.episode)
        let found = await model.addonClient.subtitles(from: model.addons, type: type, id: id)
        guard request.playbackKey == key else { return }
        let preferred = subtitleLanguage ?? ""
        subtitleTracks = found.sorted { a, b in
            let pa = SubtitleTrack.matches(a.lang, preferred: preferred), pb = SubtitleTrack.matches(b.lang, preferred: preferred)
            if pa != pb { return pa }
            return a.languageName < b.languageName
        }
        Log.info("\(found.count) subtitles for \(id)", "subtitles")
        if let language = subtitleLanguage, let first = subtitleTracks.first(where: { SubtitleTrack.matches($0.lang, preferred: language) }) {
            await selectSubtitle(first, remember: false)
        }
    }

    /// Downloads and shows one subtitle file; nil turns subtitles off.
    func selectSubtitle(_ track: SubtitleTrack?, remember: Bool = true) async {
        guard let track else {
            selectedSubtitleID = nil
            cues = []
            subtitleText = nil
            subtitleStatus = nil
            if remember { subtitleLanguage = nil }
            return
        }
        selectedSubtitleID = track.id
        subtitleStatus = "Loading \(track.languageName) subtitles…"
        if remember { subtitleLanguage = track.lang }
        do {
            let (data, _) = try await HTTPClient.shared.data("GET", track.url)
            guard selectedSubtitleID == track.id else { return }
            let parsed = SubtitleParser.parse(SubtitleParser.decode(data))
            cues = parsed
            subtitleStatus = parsed.isEmpty ? "These subtitles were empty. Try another." : nil
            Log.info("Subtitles \(track.lang) from \(track.source): \(parsed.count) lines", "subtitles")
        } catch {
            subtitleStatus = "Couldn't download these subtitles. Try another."
            Log.error("Subtitles \(track.lang): \(Log.describe(error))", "subtitles")
        }
        updateSubtitle()
    }

    private func updateSubtitle() {
        guard !cues.isEmpty else {
            if subtitleText != nil { subtitleText = nil }
            return
        }
        let text = SubtitleParser.cue(at: position - subtitleDelay, in: cues)?.text
        if text != subtitleText { subtitleText = text }
    }

    // MARK: Chapters

    private func loadChapters(of item: AVPlayerItem) async {
        let key = request.playbackKey
        guard let groups = try? await item.asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages),
              !groups.isEmpty else { return }
        var found: [PlayerChapter] = []
        for (index, group) in groups.enumerated() {
            let titleItem = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first
            let title = (try? await titleItem?.load(.stringValue)) ?? nil
            found.append(PlayerChapter(title: title ?? "Chapter \(index + 1)", time: group.timeRange.start.seconds))
        }
        if request.playbackKey == key { embeddedChapters = found }
    }

    func seek(to chapter: PlayerChapter) {
        player.seek(to: CMTime(seconds: chapter.time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        showControls()
    }

    /// The chapter playing now, for the checkmark in the menu.
    var currentChapter: PlayerChapter? { chapters.last { $0.time <= position + 0.5 } }

    // MARK: Controls

    func showControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled, self.player.timeControlStatus == .playing else { return }
            self.controlsVisible = false
        }
    }

    func toggleControls() {
        if controlsVisible { hideTask?.cancel(); controlsVisible = false } else { showControls() }
    }

    // MARK: Skip Intro

    func skipIntro() {
        guard let intro = activeIntro else { return }
        skippedIntros.insert(intro.start)
        activeIntro = nil
        player.seek(to: CMTime(seconds: intro.end, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: Up Next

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
                if self.player.timeControlStatus == .playing { self.countdown -= 1 }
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

    /// "Keep watching the credits".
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
        // The current episode counts as watched.
        let finishing = request
        if duration > 0 {
            model.record(WatchProgress(item: finishing.item, season: finishing.season, episode: finishing.episode,
                                       episodeTitle: finishing.episodeTitle, position: duration, duration: duration))
        }
        if scrobbleStarted { scrobble(.stop, progress: 100) }
        do {
            let request = try await model.playbackRequest(for: finishing.item, episode: next)
            load(request)
        } catch {
            Log.error("Next episode: \(Log.describe(error))", "player")
            failure = error.localizedDescription
            onFailure?(error.localizedDescription)
        }
    }

    // MARK: Progress

    /// AVFoundation's errors are vague; most failures here are containers or codecs it cannot decode.
    private static func explain(_ message: String?, url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ["mkv", "avi", "wmv", "flv", "webm"].contains(ext) {
            return "The built-in player cannot open .\(ext) files yet. Open it in VLC or Infuse, or pick an MP4 source."
        }
        return message ?? "This stream could not be played."
    }

    var position: Double { player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0 }
    var duration: Double {
        guard let d = player.currentItem?.duration.seconds, d.isFinite else { return 0 }
        return d
    }

    func save(force: Bool) {
        let position = self.position, duration = self.duration
        guard duration > 0, position > 5, force || abs(position - lastSaved) >= 10 else { return }
        lastSaved = position
        model.record(WatchProgress(item: request.item, season: request.season, episode: request.episode,
                                   episodeTitle: request.episodeTitle, position: position, duration: duration))
    }

    private func scrobble(_ action: TraktClient.ScrobbleAction, progress override: Double? = nil) {
        guard model.trakt.isSignedIn else { return }
        if action == .start { scrobbleStarted = true }
        let trakt = model.trakt
        let item = request.item
        let episode = request.season.flatMap { s in request.episode.map { (season: s, number: $0) } }
        let progress = override ?? (duration > 0 ? position / duration * 100 : 0)
        Task.detached {
            try? await trakt.scrobble(action, item: item, episode: episode, progress: progress)
        }
    }

    func stop() {
        save(force: true)
        if scrobbleStarted { scrobble(.stop) }
        scrobbleStarted = false
        countdownTask?.cancel()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let tickObserver { player.removeTimeObserver(tickObserver) }
        if let subtitleObserver { player.removeTimeObserver(subtitleObserver) }
        timeObserver = nil
        tickObserver = nil
        subtitleObserver = nil
        hideTask?.cancel()
        statusObservation?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        logObservers.forEach(NotificationCenter.default.removeObserver)
        logObservers = []
        Log.info("Closed at \(Int(position)) of \(Int(duration)) s", "player")
    }

    /// Links that hand the stream to another player app.
    var externalPlayers: [ExternalPlayer] { ExternalPlayer.options(for: request.url) }
}

struct PlayerChapter: Hashable, Identifiable {
    var title: String
    var time: Double
    var id: Double { time }
}

/// Skip Intro and Up Next, drawn over the system player with system components.
struct PlayerOverlay: View {
    let controller: PlayerController

    var body: some View {
        Group {
            if controller.upNextVisible, let next = controller.nextEpisode {
                UpNextCard(episode: next, countdown: controller.countdown,
                           play: { Task { await controller.playNext() } },
                           dismiss: { controller.dismissUpNext() })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if controller.activeIntro != nil {
                Button("Skip Intro") { controller.skipIntro() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .transition(.opacity)
            } else if controller.isAdvancing {
                ProgressView("Loading next episode…")
                    .padding()
                    .glassEffect(.regular, in: .rect(cornerRadius: 16))
            }
        }
        .animation(.smooth, value: controller.upNextVisible)
        .animation(.smooth, value: controller.activeIntro)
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

/// Another app that can take over a stream the built-in player cannot decode.
struct ExternalPlayer: Identifiable {
    let name: String
    let url: URL
    var id: String { name }

    static func options(for url: URL) -> [ExternalPlayer] {
        let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        var options: [ExternalPlayer] = []
        #if os(iOS)
        if let vlc = URL(string: "vlc-x-callback://x-callback-url/stream?url=\(encoded)") { options.append(ExternalPlayer(name: "VLC", url: vlc)) }
        if let infuse = URL(string: "infuse://x-callback-url/play?url=\(encoded)") { options.append(ExternalPlayer(name: "Infuse", url: infuse)) }
        #endif
        options.append(ExternalPlayer(name: "Browser", url: url))
        return options
    }
}


/// Shown with a system alert when a stream fails.
struct PlaybackFailure: Identifiable {
    let request: PlaybackRequest
    let message: String
    var id: String { request.id }
}

#if os(iOS)

/// The system player, presented the system way: full screen, with its own close button,
/// Picture in Picture, AirPlay, and audio and subtitle menus.
@MainActor
enum NativePlayer {
    static func present(_ request: PlaybackRequest, model: AppModel) {
        if PlayerEngine.needsMPV(request.url) {
            presentMPV(request, model: model)
            return
        }
        let controller = PlayerController(request: request, model: model)
        let viewController = NativePlayerViewController()
        viewController.controller = controller  // set before the view loads so the overlay can attach
        viewController.player = controller.player
        viewController.allowsPictureInPicturePlayback = true
        viewController.canStartPictureInPictureAutomaticallyFromInline = true
        viewController.modalPresentationStyle = .fullScreen
        // Whatever Apple's player can't open goes to mpv, which reads almost anything.
        controller.onFailure = { [weak viewController] message in
            Log.info("System player failed; trying mpv", "player")
            viewController?.dismiss(animated: true) {
                presentMPV(request, model: model)
            }
        }
        topViewController()?.present(viewController, animated: true)
    }

    static func presentMPV(_ request: PlaybackRequest, model: AppModel) {
        var host: UIViewController?
        let screen = MPVPlayerScreen(request: request, model: model) { host?.dismiss(animated: true) }
        let controller = UIHostingController(rootView: screen)
        controller.modalPresentationStyle = .fullScreen
        controller.view.backgroundColor = .black
        host = controller
        topViewController()?.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

/// Keeps the playback session alive for as long as the player (or its Picture in Picture window) is up.
final class NativePlayerViewController: AVPlayerViewController, AVPlayerViewControllerDelegate, UIGestureRecognizerDelegate {
    var controller: PlayerController?
    private var pictureInPictureActive = false
    private weak var restoreFrom: UIViewController?
    private var subtitleHost: UIView?
    private var optionsHost: UIView?
    private var videoBoundsObservation: NSKeyValueObservation?

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        installOverlay()
        installSubtitles()
        installOptions()
    }

    /// Subtitles sit in the content overlay (under the system controls), over the picture itself.
    private func installSubtitles() {
        guard let controller, let overlay = contentOverlayView else { return }
        let host = UIHostingController(rootView: SubtitleLayer(controller: controller))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        addChild(host)
        overlay.addSubview(host.view)
        host.didMove(toParent: self)
        subtitleHost = host.view
        videoBoundsObservation = observe(\.videoBounds, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.layoutSubtitles() }
        }
    }

    private func layoutSubtitles() {
        guard let host = subtitleHost, let overlay = contentOverlayView else { return }
        let video = videoBounds
        host.frame = video.isEmpty ? overlay.bounds : overlay.convert(video, from: view)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutSubtitles()
    }

    /// The options button, top right beside the volume control. It shows and hides with taps, like
    /// the system controls around it.
    private func installOptions() {
        guard let controller else { return }
        let host = UIHostingController(rootView: PlayerOptionsOverlay(controller: controller))
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 0),
            host.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -64),
        ])
        host.didMove(toParent: self)
        optionsHost = host.view
        let tap = UITapGestureRecognizer(target: self, action: #selector(playerTapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    @objc private func playerTapped() { controller?.toggleControls() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let options = optionsHost, let touched = touch.view else { return true }
        return !touched.isDescendant(of: options)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// Skip Intro / Up Next float above the system controls, bottom-right, in a hosting view sized to
    /// its content so the rest of the screen still reaches the player.
    private func installOverlay() {
        guard let controller else { return }
        let host = UIHostingController(rootView: PlayerOverlay(controller: controller))
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -56),
        ])
        host.didMove(toParent: self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Leaving for Picture in Picture is not the end of playback.
        if isBeingDismissed, !pictureInPictureActive { finish() }
    }

    private func finish() {
        controller?.stop()
        controller = nil
    }

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        pictureInPictureActive = true
        restoreFrom = presentingViewController
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        pictureInPictureActive = false
        if presentingViewController == nil { finish() }
    }

    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        guard presentingViewController == nil, let host = restoreFrom else { completionHandler(true); return }
        host.present(self, animated: true) { completionHandler(true) }
    }
}
#endif

#if os(macOS)

/// The system player view in its own window, with floating controls, full screen and Picture in Picture.
struct PlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let request: PlaybackRequest
    @State private var controller: PlayerController?
    @State private var failure: String?

    @Environment(\.dismissWindow) private var dismissWindow
    @State private var useMPV = false

    var body: some View {
        if useMPV || PlayerEngine.needsMPV(request.url) {
            MPVPlayerScreen(request: request, model: model) { dismissWindow() }
                .navigationTitle(request.displayTitle)
        } else {
            systemPlayer
        }
    }

    private var systemPlayer: some View {
        Group {
            if let controller {
                SystemPlayerView(player: controller.player)
                    .overlay { SubtitleLayer(controller: controller).padding(.bottom, 50) }
                    .overlay(alignment: .bottomTrailing) {
                        PlayerOverlay(controller: controller).padding(.bottom, 60)
                    }
                    .overlay(alignment: .topTrailing) {
                        PlayerOptionsOverlay(controller: controller).padding(16)
                    }
                    .onContinuousHover { _ in controller.showControls() }
            } else {
                Color.black
            }
        }
        .ignoresSafeArea()
        .navigationTitle(controller?.request.displayTitle ?? request.displayTitle)
        .onAppear {
            guard controller == nil else { return }
            let controller = PlayerController(request: request, model: model)
            controller.onFailure = { _ in
                controller.stop()
                useMPV = true
            }
            self.controller = controller
        }
        .onDisappear { controller?.stop() }
        .alert("Can't play this stream", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            ForEach(ExternalPlayer.options(for: request.url)) { option in
                Button("Open in \(option.name)") { openURL(option.url) }
            }
            Button("Copy Link") { Clipboard.copy(request.url.absoluteString) }
            Button("Close", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }
}

private struct SystemPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = true
        view.showsSharingServiceButton = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
#endif
