import SwiftUI
import NextupKit

struct ArtworkImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill

    var body: some View {
        // The image is an overlay on a shape that takes exactly the offered size. A filled image
        // laid out directly would report its own (wider) size and push the whole page past the
        // screen edges.
        Rectangle()
            .fill(.clear)
            .overlay {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: contentMode)
                    case .failure:
                        Rectangle().fill(.quaternary).overlay(Image(systemName: "film").foregroundStyle(.secondary))
                    default:
                        Rectangle().fill(.quaternary)
                    }
                }
            }
            .clipped()
    }
}

/// How a Home row draws its titles.
enum RailStyle: Hashable {
    case poster
    case wide
    case top10
}

private struct CardShape: ViewModifier {
    func body(content: Content) -> some View {
        content.clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

/// Portrait poster with the title under it.
struct PosterCard: View {
    let item: MediaItem
    var width: CGFloat? = nil
    var progress: Double? = nil
    var caption: String? = nil
    var showsTitle = true
    /// A download still arriving: the poster is uncovered by a sweep with the percentage on top.
    var downloadFraction: Double? = nil
    var downloadStatus: String? = nil

    var body: some View {
        let width = self.width ?? Theme.railPosterWidth
        return VStack(alignment: .leading, spacing: 8) {
            ArtworkImage(url: item.posterURL)
                .frame(width: width, height: width / Theme.posterAspect)
                .overlay(alignment: .bottom) {
                    if let progress, progress > 0 { ProgressView(value: progress).padding(10) }
                }
                .overlay {
                    if let downloadFraction { DownloadSweep(fraction: downloadFraction, status: downloadStatus) }
                }
                .modifier(CardShape())
            if showsTitle {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.subheadline).lineLimit(1)
                    if let caption, !caption.isEmpty { Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Landscape card: backdrop art with the title over a soft scrim, like a TV app's wide row.
struct WideCard: View {
    let item: MediaItem
    var width: CGFloat? = nil
    var progress: Double? = nil
    var caption: String? = nil
    var showsTitle = true

    var body: some View {
        let width = self.width ?? Theme.railWideWidth
        return ArtworkImage(url: item.backdropURL ?? item.posterURL)
            .frame(width: width, height: width / Theme.wideAspect)
            .overlay {
                if showsTitle || (progress ?? 0) > 0 {
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    if showsTitle {
                        Text(item.title).font(.subheadline.weight(.bold)).lineLimit(1)
                        if let caption, !caption.isEmpty { Text(caption).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
                    }
                    if let progress, progress > 0 { ProgressView(value: progress).padding(.top, 2) }
                }
                .padding(12)
            }
            .modifier(CardShape())
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}

/// Ranked poster for Top 10 rows: a large outlined number tucked behind the poster.
struct Top10Card: View {
    let item: MediaItem
    let rank: Int

    var body: some View {
        let width = Theme.railPosterWidth
        return HStack(alignment: .bottom, spacing: -width * 0.18) {
            Text("\(rank)")
                .font(.system(size: width * 0.95, weight: .heavy, design: .rounded))
                .foregroundStyle(.secondary)
                .offset(y: width * 0.12)
            ArtworkImage(url: item.posterURL)
                .frame(width: width, height: width / Theme.posterAspect)
                .modifier(CardShape())
        }
        .contentShape(Rectangle())
        .accessibilityLabel("Number \(rank), \(item.title)")
    }
}

/// A titled horizontal row (a Home "branch").
struct PosterRail<Item: Identifiable, Card: View>: View {
    let title: String
    let items: [Item]
    /// When set, the header becomes a link to the whole list, with filters ("Movie night ›").
    var seeAll: BrowseSource? = nil
    /// Where the row comes from (the addon's name), shown after the title in secondary text.
    var tag: String? = nil
    /// Called when the last card scrolls into view, to load the next page.
    var onReachEnd: (() -> Void)? = nil
    @ViewBuilder var card: (Item) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let seeAll {
                    NavigationLink(value: seeAll) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            header
                            Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    header
                }
            }
            .font(.title3.weight(.bold))
            .padding(.horizontal, Theme.gutter)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        card(item).onAppear {
                            if let onReachEnd, item.id == items.last?.id { onReachEnd() }
                        }
                    }
                }
                .padding(.horizontal, Theme.gutter)
                .scrollTargetLayout()
            }
            .scrollClipDisabled()
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

extension PosterRail {
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).lineLimit(1)
            if let tag, !tag.isEmpty {
                Text(tag).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// The hold (iPhone/iPad) and right-click (Mac) menu on every title card in the app.
struct TitleContextMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let item: MediaItem
    var onRemove: (() -> Void)? = nil

    var body: some View {
        Section {
            Button {
                model.toggleWatchlist(item)
            } label: {
                model.isOnWatchlist(item)
                    ? Label("Remove from Watchlist", systemImage: "bookmark.slash")
                    : Label("Add to Watchlist", systemImage: "bookmark")
            }
            Button {
                model.toggleFavorite(item)
            } label: {
                model.isFavorite(item)
                    ? Label("Remove from Favorites", systemImage: "heart.slash")
                    : Label("Add to Favorites", systemImage: "heart")
            }
            if item.kind == .movie {
                Button {
                    model.markWatched(item)
                } label: {
                    Label("Mark as Watched", systemImage: "checkmark.circle")
                }
            }
        }
        if let imdb = item.imdbID, let url = URL(string: "https://www.imdb.com/title/\(imdb)/") {
            Section {
                ShareLink(item: url, subject: Text(item.title)) { Label("Share", systemImage: "square.and.arrow.up") }
                Button { openURL(url) } label: { Label("Open on IMDb", systemImage: "safari") }
            }
        }
        if let onRemove {
            Section {
                Button(role: .destructive, action: onRemove) {
                    Label("Remove from Continue Watching", systemImage: "xmark.circle")
                }
            }
        }
    }
}
