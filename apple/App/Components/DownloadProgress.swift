import SwiftUI
import NextupKit

/// A download's progress over its artwork, like the Flutter app: the part still to come sits under a
/// dark scrim, a clockwise sweep from 12 o'clock uncovers the art, and the percentage is on top.
/// Paused, waiting and failed downloads name their state under the percentage.
struct DownloadSweep: View {
    let fraction: Double
    var status: String? = nil
    /// Smaller type for episode stills and small posters.
    var compact = false

    var body: some View {
        SweepRemainder(fraction: min(1, max(0, fraction)))
            .fill(.black.opacity(0.62))
            .overlay {
                VStack(spacing: 2) {
                    Text("\(Int((min(1, max(0, fraction)) * 100).rounded(.down)))%")
                        .font(compact ? .title3.weight(.heavy) : .title2.weight(.heavy))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    if let status {
                        Text(status)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.55), radius: 8)
                .padding(6)
            }
            .clipped()
            .allowsHitTesting(false)
            .animation(.linear(duration: 0.4), value: fraction)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Downloading, \(Int(fraction * 100)) percent" + (status.map { ", \($0)" } ?? ""))
    }
}

/// The wedge the sweep has not reached yet: from the sweep's edge clockwise back to 12 o'clock.
private struct SweepRemainder: Shape {
    var fraction: Double

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        if fraction >= 1 { return Path() }
        if fraction <= 0.001 { return Path(rect) }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // Only has to clear the corners; the view clips it to the artwork.
        let radius = hypot(rect.width, rect.height)
        var path = Path()
        path.move(to: center)
        // Angles grow clockwise on screen (y points down), so this runs from the sweep's edge to the top.
        path.addArc(center: center, radius: radius, startAngle: .degrees(-90 + 360 * fraction),
                    endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// A ring that fills as the download arrives, drawn at the size of an SF Symbol so it can stand in
/// for the download icon inside a system button.
struct DownloadDial: View {
    let fraction: Double
    var paused = false

    var body: some View {
        Image(systemName: "circle")
            .hidden()
            .overlay {
                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height)
                    let line = max(2, side * 0.11)
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.4), lineWidth: line)
                        Circle()
                            .trim(from: 0, to: max(0.02, min(1, fraction)))
                            .stroke(.tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: paused ? "arrow.down" : "pause.fill")
                            .resizable()
                            .scaledToFit()
                            .fontWeight(.bold)
                            .frame(width: side * 0.36, height: side * 0.36)
                    }
                    .padding(line / 2)
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .animation(.linear(duration: 0.4), value: fraction)
    }
}

extension DownloadRecord {
    /// What the sweep says under the percentage, when the download isn't simply running.
    var sweepStatus: String? {
        switch state {
        case .paused: return "Paused"
        case .queued: return "Waiting"
        case .failed: return "Failed"
        case .downloading, .finished: return nil
        }
    }
}

extension Array where Element == DownloadRecord {
    /// Bytes received over bytes expected across these downloads (episodes of one show).
    var combinedFraction: Double {
        let total = reduce(Int64(0)) { $0 + $1.totalBytes }
        guard total > 0 else { return 0 }
        return Double(reduce(Int64(0)) { $0 + Swift.min($1.receivedBytes, $1.totalBytes) }) / Double(total)
    }
}
