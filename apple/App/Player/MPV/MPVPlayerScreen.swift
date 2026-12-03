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
    private var landscapePhone: Bool { verticalSizeClass == .compact }
    #else
    private let compact = false
    private let landscapePhone = false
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
            Group {
                controls
                transport.ignoresSafeArea()
            }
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
            MPVVideoView(player: player)
        }
        #else
        MPVVideoView(player: player)
        #endif
    }

    private func transportButton(_ title: String, _ symbol: String, size: CGFloat, glyph: CGFloat,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) { PlayerGlyph(symbol: symbol, size: size, glyph: glyph) }
            .accessibilityLabel(title)
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
    }

    /// Back, play/pause and forward, centred on the whole screen whatever the bars above and below hold.
    private var transport: some View {
        GlassEffectContainer(spacing: compact ? 28 : 40) {
            HStack(spacing: compact ? 28 : 40) {
                transportButton("Back 10 Seconds", "gobackward.10", size: compact ? 60 : 68, glyph: compact ? 26 : 30) {
                    session.skip(-10)
                }
                transportButton(session.isPaused ? "Play" : "Pause", session.isPaused ? "play.fill" : "pause.fill",
                                size: compact ? 88 : 100, glyph: compact ? 42 : 48) {
                    session.togglePause()
                }
                .keyboardShortcut(.space, modifiers: [])
                transportButton("Forward 10 Seconds", "goforward.10", size: compact ? 60 : 68, glyph: compact ? 26 : 30) {
                    session.skip(10)
                }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                transportButton("Close", "xmark", size: PlayerGlyph.barSize, glyph: PlayerGlyph.barGlyph) { onClose() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                #if os(iOS)
                AirPlayButton()
                    .frame(width: PlayerGlyph.barSize, height: PlayerGlyph.barSize)
                    .glassEffect(.regular.interactive(), in: .circle)
                if session.pictureInPicture.isPossible {
                    transportButton("Picture in Picture", "pip.enter", size: PlayerGlyph.barSize, glyph: PlayerGlyph.barGlyph) {
                        session.pictureInPicture.start()
                    }
                }
                #endif
                MPVOptionsMenu(session: session)
            }
            .padding(.horizontal)
            .padding(.top, 8)

            Spacer()

            VStack(alignment: .leading, spacing: 8) {
                PlayerInfoBlock(info: session.info, compact: compact, short: landscapePhone)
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

/// One symbol in a round player control. Every control in a row shares a size, so the glass circles
/// line up: 48 points in the top bar, larger for the transport in the middle.
struct PlayerGlyph: View {
    static let barSize: CGFloat = 48
    static let barGlyph: CGFloat = 19

    let symbol: String
    var size: CGFloat = barSize
    var glyph: CGFloat = barGlyph

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: glyph, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size, height: size)
            .contentShape(.circle)
    }
}
