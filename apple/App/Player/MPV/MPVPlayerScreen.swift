import SwiftUI
import NextupKit
#if os(iOS)
import AVFoundation
#endif

/// The player: mpv's picture with system controls on Liquid Glass. Close, AirPlay, Picture in Picture
/// and options at the top; skip back, play/pause and skip forward in the centre; the title's details
/// (left) and scrubber at the bottom. Skip Intro, Up Next and registered overlays (such as X-Ray) float above.
struct MPVPlayerScreen: View {
    let session: MPVSession
    let onClose: () -> Void
    @State private var scrubbing: Double?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// iPhone, either way round: a smaller logo and a two-line description.
    private var compact: Bool { horizontalSizeClass == .compact || verticalSizeClass == .compact }
    #else
    private let compact = false
    #endif

    private var player: MPVPlayer { session.player }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            video
                .ignoresSafeArea()
            PlayerGestures(session: session)
                .ignoresSafeArea()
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
            // X-Ray and friends are for the film itself, not its trailer.
            if !session.request.isClip {
                ForEach(PlayerOverlays.registered, id: \.id) { overlay in
                    overlay.view(context)
                }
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
        } else {
            MPVVideoView(layer: player.layer, pictureInPictureLayer: player.renderer?.displayLayer)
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
                PlayerInfoBlock(info: session.info, compact: compact)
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
