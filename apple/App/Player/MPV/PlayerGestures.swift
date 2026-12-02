import SwiftUI
import NextupKit
#if os(iOS)
import AVFoundation
import MediaPlayer
#endif

/// The touch layer over the picture, as in the original Nextup app:
/// - tap shows or hides the controls;
/// - swipe up or down on the left third for screen brightness, on the right third for the device volume
///   (the middle third ignores vertical swipes);
/// - swipe left or right to seek (up to two minutes across the screen), applied on release.
/// Swipes that start within 24 points of a side edge are left to the system.
struct PlayerGestures: View {
    let session: MPVSession

    enum Mode { case brightness, volume, seek }

    @State private var mode: Mode?
    @State private var startValue = 0.0
    @State private var value = 0.0
    @State private var ignored = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { session.toggleControls() }
                #if os(iOS)
                .gesture(DragGesture(minimumDistance: 12)
                    .onChanged { changed($0, in: geometry.size) }
                    .onEnded { _ in ended() })
                .background(SystemVolume.Host().frame(width: 1, height: 1).opacity(0.01))
                #endif
        }
        .overlay(alignment: .top) {
            if let mode { hud(mode).padding(.top, 72).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: mode)
    }

    // MARK: Gesture

    #if os(iOS)
    private func changed(_ drag: DragGesture.Value, in size: CGSize) {
        if mode == nil, !ignored {
            let x = drag.startLocation.x
            guard x > 24, x < size.width - 24 else { ignored = true; return }
            hideTask?.cancel()
            let dx = abs(drag.translation.width), dy = abs(drag.translation.height)
            if dx > dy {
                guard session.duration > 0 else { ignored = true; return }
                mode = .seek
                startValue = session.position
            } else if x < size.width / 3 {
                mode = .brightness
                startValue = Screen.brightness
            } else if x > size.width * 2 / 3 {
                mode = .volume
                startValue = SystemVolume.current
            } else {
                ignored = true  // The middle third does nothing on vertical swipes.
                return
            }
        }
        guard let mode, !ignored else { return }
        switch mode {
        case .seek:
            let span = min(120, session.duration)
            value = min(max(0, startValue + drag.translation.width / size.width * span), session.duration)
        case .brightness:
            value = clamp(startValue - drag.translation.height / size.height)
            Screen.brightness = value
        case .volume:
            value = clamp(startValue - drag.translation.height / size.height)
            SystemVolume.set(value)
        }
    }

    private func ended() {
        if mode == .seek { session.seek(to: value) }
        ignored = false
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            mode = nil
        }
    }
    #endif

    private func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    // MARK: HUD

    @ViewBuilder
    private func hud(_ mode: Mode) -> some View {
        HStack(spacing: 12) {
            switch mode {
            case .seek:
                let delta = value - startValue
                Image(systemName: delta < 0 ? "backward.fill" : "forward.fill")
                Text("\(delta < 0 ? "−" : "+")\(MPVOptionsMenu.clock(abs(delta)))  ·  \(MPVOptionsMenu.clock(value))")
                    .monospacedDigit()
            case .brightness:
                Image(systemName: "sun.max.fill")
                ProgressView(value: value).frame(width: 140)
            case .volume:
                Image(systemName: value == 0 ? "speaker.slash.fill" : value < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
                    .frame(width: 24)
                ProgressView(value: value).frame(width: 140)
            }
        }
        .font(.headline)
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
    }
}

#if os(iOS)
/// The screen's brightness, through the window scene.
@MainActor
private enum Screen {
    private static var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }

    static var brightness: Double {
        get { Double(screen?.brightness ?? 0.5) }
        set { screen?.brightness = CGFloat(newValue) }
    }
}

/// The device volume. iOS only lets apps change it through the system volume view, which must be on
/// screen (kept invisible here); while it is, iOS also skips its own volume popup, so only our HUD shows.
@MainActor
enum SystemVolume {
    private static let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

    static var current: Double { Double(AVAudioSession.sharedInstance().outputVolume) }

    static func set(_ value: Double) {
        guard let slider = view.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(Float(value), animated: false)
        slider.sendActions(for: .valueChanged)
    }

    struct Host: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView {
            let container = UIView()
            container.isUserInteractionEnabled = false
            view.removeFromSuperview()
            container.addSubview(view)
            return container
        }
        func updateUIView(_ view: UIView, context: Context) {}
    }
}
#endif
