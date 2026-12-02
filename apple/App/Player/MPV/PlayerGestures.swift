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
/// - swipe left or right to seek (up to two minutes across the screen), applied on release;
/// - double-tap the left or right third to go back or forward 10 seconds (taps in a row add up);
/// - press and hold to play at 2× until you let go;
/// - pinch out to zoom the picture to fill the screen, pinch in to fit it.
/// Swipes that start within 24 points of a side edge are left to the system.
struct PlayerGestures: View {
    let session: MPVSession

    enum Mode { case brightness, volume, seek }

    @State private var mode: Mode?
    @State private var startValue = 0.0
    @State private var value = 0.0
    @State private var ignored = false
    @State private var hideTask: Task<Void, Never>?
    /// Double-tap skips and the 2× hold, shown as a small badge on that side.
    @State private var flash: Flash?
    @State private var flashTask: Task<Void, Never>?
    @State private var speedBeforeHold: Double?

    enum Flash: Equatable { case skip(Int), speed }

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { location in
                    doubleTap(at: location, width: geometry.size.width)
                }
                .onTapGesture { session.toggleControls() }
                .onLongPressGesture(minimumDuration: 0.4, maximumDistance: 12) {
                    startHold()
                } onPressingChanged: { pressing in
                    if !pressing { endHold() }
                }
                #if os(iOS)
                .gesture(DragGesture(minimumDistance: 12)
                    .onChanged { changed($0, in: geometry.size) }
                    .onEnded { _ in ended() })
                .simultaneousGesture(MagnifyGesture(minimumScaleDelta: 0.08).onEnded { pinch in
                    zoom(fill: pinch.magnification > 1)
                })
                .background(SystemVolume.Host().frame(width: 1, height: 1).opacity(0.01))
                #endif
        }
        .overlay(alignment: .top) {
            if let mode { hud(mode).padding(.top, 72).transition(.opacity) }
        }
        .overlay(alignment: flashAlignment) {
            if let flash { flashBadge(flash).padding(48).transition(.opacity.combined(with: .scale(scale: 0.9))) }
        }
        .animation(.easeOut(duration: 0.2), value: mode)
        .animation(.easeOut(duration: 0.15), value: flash)
    }

    // MARK: Pinch

    /// Pinch out to zoom the picture to fill the screen, pinch in to fit it again, as in Apple's player.
    private func zoom(fill: Bool) {
        guard session.player.fillsScreen != fill else { return }
        session.player.fillsScreen = fill
    }

    // MARK: Double tap and hold

    private func doubleTap(at location: CGPoint, width: CGFloat) {
        let step: Int
        if location.x < width / 3 { step = -10 } else if location.x > width * 2 / 3 { step = 10 } else {
            session.togglePause()
            return
        }
        session.skip(Double(step))
        // Taps in a row on the same side add up: 10, 20, 30 seconds…
        if case .skip(let total) = flash, total.signum() == step.signum() {
            show(.skip(total + step), for: 0.8)
        } else {
            show(.skip(step), for: 0.8)
        }
    }

    private func startHold() {
        guard speedBeforeHold == nil else { return }
        speedBeforeHold = session.player.speed
        session.player.setSpeed(2)
        flashTask?.cancel()
        flash = .speed
    }

    private func endHold() {
        guard let before = speedBeforeHold else { return }
        speedBeforeHold = nil
        session.player.setSpeed(before)
        if flash == .speed { flash = nil }
    }

    private func show(_ value: Flash, for seconds: Double) {
        flash = value
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            flash = nil
        }
    }

    private var flashAlignment: Alignment {
        switch flash {
        case .skip(let total): return total < 0 ? .leading : .trailing
        default: return .top
        }
    }

    private func flashBadge(_ value: Flash) -> some View {
        HStack(spacing: 8) {
            switch value {
            case .skip(let total):
                Image(systemName: total < 0 ? "gobackward" : "goforward")
                Text("\(abs(total)) s").monospacedDigit()
            case .speed:
                Image(systemName: "forward.fill")
                Text("2×")
            }
        }
        .font(.headline)
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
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
