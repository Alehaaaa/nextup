import SwiftUI
import NextupKit

// MARK: - Overlays

/// What an overlay drawn over the player (such as X-Ray) can read and do.
struct PlayerOverlayContext {
    let request: PlaybackRequest
    let position: Double
    let duration: Double
    let isPaused: Bool
    let controlsVisible: Bool
    /// The subtitle line on screen, in file time, when a subtitle track is on.
    let subtitleCue: SubtitleCue?
    let play: () -> Void
    let pause: () -> Void
    let seek: (Double) -> Void
}

/// Extra layers over the video, above the picture and below the controls. Features register once at
/// launch: `PlayerOverlays.register(id: "xray") { context in AnyView(XRayOverlay(context: context)) }`.
@MainActor
enum PlayerOverlays {
    struct Overlay {
        let id: String
        let view: (PlayerOverlayContext) -> AnyView
    }

    private(set) static var registered: [Overlay] = []

    static func register(id: String, view: @escaping (PlayerOverlayContext) -> AnyView) {
        registered.removeAll { $0.id == id }
        registered.append(Overlay(id: id, view: view))
    }
}

// MARK: - Presenting

#if os(iOS)
/// Opens the player full screen. One session plays at a time; it outlives the full-screen view while
/// Picture in Picture is up.
@MainActor
enum NativePlayer {
    private static var session: MPVSession?
    private static var host: UIViewController?

    static func present(_ request: PlaybackRequest, model: AppModel) {
        finish()
        let session = MPVSession(request: request, model: model)
        let host = UIHostingController(rootView: MPVPlayerScreen(session: session) { NativePlayer.close() })
        host.modalPresentationStyle = .fullScreen
        // Controls float over video, so they always use the dark look, even when the app is in light mode.
        host.overrideUserInterfaceStyle = .dark
        host.view.backgroundColor = .black
        // Dark glass and menus over the video, whatever the app's appearance.
        host.overrideUserInterfaceStyle = .dark

        let pip = session.pictureInPicture
        pip.onStart = { [weak host] in
            // Started from the button inside the app: step aside so the app can be used.
            if UIApplication.shared.applicationState == .active, host?.presentingViewController != nil {
                host?.dismiss(animated: true)
            }
        }
        pip.onRestore = { [weak host] completion in
            guard let host, host.presentingViewController == nil, let top = topViewController() else { completion(true); return }
            top.present(host, animated: true) { completion(true) }
        }
        pip.onStop = { [weak host] in
            // Closed from the floating window: playback is over.
            if host?.presentingViewController == nil { finish() }
        }

        self.session = session
        self.host = host
        topViewController()?.present(host, animated: true)
    }

    /// The close button.
    static func close() {
        let host = self.host
        finish()
        host?.dismiss(animated: true)
    }

    private static func finish() {
        session?.close()
        session = nil
        host = nil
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
#endif

#if os(macOS)
/// The player in its own window.
struct PlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    let request: PlaybackRequest
    @State private var session: MPVSession?

    var body: some View {
        Group {
            if let session {
                MPVPlayerScreen(session: session) { dismissWindow() }
            } else {
                Color.black
            }
        }
        .navigationTitle(session?.request.displayTitle ?? request.displayTitle)
        .onAppear {
            if session == nil { session = MPVSession(request: request, model: model) }
        }
        .onDisappear { session?.close() }
    }
}
#endif

// MARK: - Other players

/// Another app that can take over a stream.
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

/// Shown with a system alert when a stream can't be found or resolved.
struct PlaybackFailure: Identifiable {
    let request: PlaybackRequest
    let message: String
    var id: String { request.id }
}
