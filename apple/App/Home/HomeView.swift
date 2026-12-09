import SwiftUI
import NextupKit

/// The hero on top, then the rows ("branches") in the user's order, as in the Flutter app:
/// Continue Watching, Top 10, watchlist and favourites, tracker rows, then addon catalogs.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var heroes: [MediaItem] = []
    @State private var heroLogos: [String: URL] = [:]
    @State private var refresh = 0

    var body: some View {
        let rows = model.homeRows
        let showHero = !heroes.isEmpty && model.preferences.showHero
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if showHero {
                    HeroCarousel(items: heroes, logos: heroLogos)
                        .padding(.bottom, 30)
                }
                ForEach(rows) { row in
                    HomeRowView(row: row, refresh: refresh)
                }
                if !model.hasTMDB && model.browsableCatalogs.isEmpty {
                    GetStartedCard()
                        .padding(.horizontal, Theme.gutter)
                        .padding(.top, showHero ? 0 : 24)
                }
                NavigationLink { HomeEditorView() } label: {
                    Label("Edit Home", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity)
            }
            .padding(.bottom, 40)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .ignoresSafeArea(edges: showHero ? .top : [])
        .navigationTitle("Home")
        .rootTitle(hidden: true)
        .toolbar {
            // The shortcuts pinned in Settings → Home → Quick Access (Clips unless changed), then Settings.
            ToolbarItemGroup(placement: .primaryAction) {
                ForEach(model.preferences.quickAccess) { shortcut in
                    NavigationLink { shortcut.destination } label: {
                        Label(shortcut.title, systemImage: shortcut.symbol)
                    }
                }
            }
            SettingsToolbarItem()
        }
        .refreshable {
            await model.refreshWatchedHistory(force: true)
            refresh += 1
            await loadHero()
        }
        .task(id: "\(model.accountsRevision)-\(model.addons.count)") {
            async let lists: Void = model.refreshMDBListLists()
            async let traktLists: Void = model.refreshTraktLists()
            await loadHero()
            await lists
            await traktLists
        }
    }

    /// Featured titles: this week's trending with artwork when TMDB is set up (leaving out today's
    /// Top 10, so the carousel and that row show different titles), else the first addon catalog.
    private func loadHero() async {
        let tmdb = model.tmdb
        var items: [MediaItem] = []
        if tmdb.isConfigured {
            async let week = tmdb.trendingThisWeek()
            async let today = tmdb.trendingToday()
            let topTen = Set(((try? await today) ?? []).prefix(10).map(\.id))
            items = ((try? await week) ?? []).filter { !topTen.contains($0.id) }
        } else if let first = model.browsableCatalogs.first {
            items = ((try? await model.addonClient.catalog(from: first.addon, catalog: first.catalog,
                                                          genre: first.catalog.requiredGenre)) ?? []).map(\.mediaItem)
        }
        heroes = Array(items.filter { $0.backdropURL != nil }.prefix(6))
        guard tmdb.isConfigured else { return }
        var logos: [String: URL] = [:]
        await withTaskGroup(of: (String, URL?).self) { group in
            for hero in heroes {
                guard let id = hero.tmdbID else { continue }
                group.addTask { (hero.id, try? await tmdb.logo(kind: hero.kind, tmdbID: id)) }
            }
            for await (id, url) in group { if let url { logos[id] = url } }
        }
        heroLogos = logos
    }
}

/// Full-bleed hero that pages through a few featured titles. The artwork extends under the
/// glass toolbar and sidebar, and the controls sit on Liquid Glass.
private struct HeroCarousel: View {
    let items: [MediaItem]
    let logos: [String: URL]
    @State private var page: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    HeroPage(item: item, logoURL: logos[item.id])
                        .containerRelativeFrame(.horizontal)
                        .id(item.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        // Edge to edge in landscape too: pages are sized to the full width, not the width
        // between the notch and the home indicator, so the next page never peeks in.
        .ignoresSafeArea(edges: .horizontal)
        .frame(height: HeroPage.height)
        .overlay(alignment: .bottom) {
            // Page dots, like the system page control.
            HStack(spacing: 7) {
                ForEach(items) { item in
                    Circle()
                        .fill(item.id == (page ?? items.first?.id) ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.bottom, 10)
            .accessibilityHidden(true)
        }
    }
}

private struct HeroPage: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    var logoURL: URL?
    @Environment(\.verticalSizeClass) private var verticalSize

    static var height: CGFloat {
        #if os(macOS)
        return 560
        #else
        // Tall enough that the artwork's top clears the status bar and the glass toolbar and the
        // subject sits in the open, as when the page is pulled down.
        return UIDevice.current.userInterfaceIdiom == .pad ? 720 : 700
        #endif
    }

    var body: some View {
        ZStack(alignment: .bottom) {
                ArtworkImage(url: item.backdropURL)
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.height)
                    .clipped()
                    .backgroundExtensionEffect()
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.4),
                    .init(color: Theme.background.opacity(0.65), location: 0.78),
                    .init(color: Theme.background, location: 1),
                ], startPoint: .top, endPoint: .bottom)
                // Centered, title-card style, like a TV app's featured slot.
                VStack(spacing: 12) {
                    if let logoURL {
                        AsyncImage(url: logoURL) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            Color.clear
                        }
                        .frame(maxWidth: 320, maxHeight: 120)
                        .accessibilityLabel(item.title)
                    } else {
                        Text(item.title)
                            .font(.largeTitle.bold())
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                    }
                    HeroFacts(item: item)
                    if !item.overview.isEmpty {
                        Text(item.overview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 720)
                    }
                    GlassEffectContainer {
                        HStack(spacing: 10) {
                            NavigationLink(value: item) { Label("Details", systemImage: "info.circle") }
                                .buttonStyle(.glassProminent)
                            Button { model.toggleWatchlist(item) } label: {
                                Label("Watchlist", systemImage: model.isOnWatchlist(item) ? "bookmark.fill" : "bookmark")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                        }
                    }
                    .controlSize(.large)
                }
                // The page runs under the notch in landscape; keep the text clear of it.
                .padding(.horizontal, verticalSize == .compact ? 72 : Theme.gutter)
                .padding(.bottom, 36)
        }
    }
}

private struct HeroFacts: View {
    let item: MediaItem

    var body: some View {
        HStack(spacing: 8) {
            if let year = item.year { Text(String(year)) }
            if item.year != nil, item.rating != nil { Text("·").foregroundStyle(.secondary) }
            if let rating = item.rating { Label(String(format: "%.1f", rating), systemImage: "star.fill").labelStyle(.titleAndIcon) }
            Text("·").foregroundStyle(.secondary)
            Text(item.kind == .movie ? "Movie" : "Series")
        }
        .font(.subheadline.weight(.medium))
    }
}

private struct GetStartedCard: View {
    var error: String? = nil

    var body: some View {
        ContentUnavailableView {
            Label("Set up Nextup", systemImage: "sparkles")
        } description: {
            Text(error ?? "Add a TMDB token for Home rows and search, install addons for catalogs and streams, and connect a debrid service to play.")
        } actions: {
            #if os(macOS)
            SettingsLink { Text("Open Settings") }
            #else
            SettingsButton()
            #endif
        }
    }
}

#if !os(macOS)
private struct SettingsButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Button("Open Settings") { model.showingSettings = true }
    }
}
#endif
