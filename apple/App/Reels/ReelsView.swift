import AVKit
import SwiftUI
import NextupKit

/// A vertical, swipeable feed: clips start on arrival, tap to pause, jump to the title from any clip.
struct ReelsView: View {
    @Environment(AppModel.self) private var model
    @State private var feed = ReelsFeed()
    /// The clip playing, set once scrolling stops.
    @State private var current: String?
    /// The page the scroll view is on, which moves during a swipe.
    @State private var visible: String?
    @State private var scrolling = false

    var body: some View {
        // Pages are sized to the whole screen, safe areas included, and the scroll view adds no
        // insets of its own, so every page snaps to the same place and its controls sit where the
        // safe area says, clear of the toolbar and the tab bar.
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let page = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(feed.reels) { reel in
                        ReelPage(feed: feed, reel: reel, isCurrent: current == reel.id, insets: insets)
                            .frame(width: page.width, height: page.height)
                            .id(reel.id)
                            .onAppear {
                                if reel.id == feed.reels.suffix(4).first?.id { Task { await feed.loadMore(tmdb: model.tmdb) } }
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(0, for: .scrollContent)
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $visible)
            // The page on screen only changes once the swipe has settled: starting players and
            // lookups mid-swipe used to stall the snap halfway between two clips.
            .onScrollPhaseChange { _, phase in
                scrolling = phase != .idle
                if !scrolling, current != visible { current = visible }
            }
            .onChange(of: visible) { _, now in
                if !scrolling, current != now { current = now }
            }
            .scrollIndicators(.hidden)
            .ignoresSafeArea()
        }
        .background(.black)
        .overlay {
            if feed.reels.isEmpty {
                if let message = feed.message {
                    ContentUnavailableView("Clips", systemImage: "play.rectangle.on.rectangle", description: Text(message))
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle("Clips")
        .toolbar(removing: .title)
        .task { if feed.reels.isEmpty { await feed.loadMore(tmdb: model.tmdb) } }
        .task(id: current) {
            if current == nil, let first = feed.reels.first { current = first.id; visible = first.id }
            if let reel = feed.reels.first(where: { $0.id == current }) {
                let model = model
                await feed.prepare(around: reel) { await model.ratings(for: $0) }
            }
        }
        .onChange(of: feed.reels.count) { _, _ in
            if current == nil, let first = feed.reels.first { current = first.id; visible = first.id }
        }
    }
}
