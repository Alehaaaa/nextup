import SwiftUI
import NextupKit

/// The Discover tab: one browse grid with a Source picker in front of the filters, as in the
/// Flutter app (TMDB, Continue Watching, your lists, Trakt, then every addon catalog). The last
/// source is remembered.
struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("nextup.discover.source") private var storedSource = ""

    var body: some View {
        let source = currentSource
        BrowseView(source: source, title: "Discover")
            .id(source)
            .task(id: model.accountsRevision) {
                async let trakt: Void = model.refreshTraktLists()
                await model.refreshMDBListLists()
                await trakt
            }
            .toolbar {
                ToolbarItem(placement: .navigation) { sourceMenu(current: source) }
                SettingsToolbarItem()
            }
    }

    private struct SourceGroup: Identifiable {
        let name: String
        var sources: [BrowseSource]
        var id: String { name }
    }

    private var options: [SourceGroup] {
        var mine: [BrowseSource] = []
        if model.hasTMDB { mine.append(.tmdbDiscover) }
        mine += [.continueWatching, .watchlist, .favorites, .recentlyWatched]
        var sections = [SourceGroup(name: "Nextup", sources: mine)]
        if model.trakt.isSignedIn {
            var personal: [BrowseSource] = [.traktLibrary(.recommendations), .traktPaused, .traktCalendar, .traktWatchlist]
            personal += [TraktLibrary.history, .collection, .ratings, .favorites].map { BrowseSource.traktLibrary($0) }
            sections.append(SourceGroup(name: "Trakt", sources: personal))
        }
        // Trakt's charts are public: they work before signing in.
        for kind in [MediaKind.movie, .series] {
            sections.append(SourceGroup(name: kind == .movie ? "Trakt Movies" : "Trakt Shows",
                                        sources: TraktChart.allCases.filter { $0.supports(kind) }.map { BrowseSource.traktChart($0, kind) }))
        }
        let lists = model.traktLists + model.traktPopularLists.filter { list in !model.traktLists.contains { $0.id == list.id } }
        if !lists.isEmpty { sections.append(SourceGroup(name: "Trakt Lists", sources: lists.map { BrowseSource.traktList($0) })) }
        if model.simkl.isSignedIn {
            sections.append(SourceGroup(name: "Simkl", sources: SimklClient.Status.allCases.map { .simkl($0.rawValue) }))
        }
        if model.mdblist.isConfigured {
            sections.append(SourceGroup(name: "MDBList", sources: [.mdblistWatchlist] + model.mdblistLists.map { .mdblist(id: $0.id, name: $0.name) }))
        }
        var byAddon: [SourceGroup] = []
        for entry in model.browsableCatalogs {
            let source = BrowseSource.addonCatalog(addonID: entry.addon.id, type: entry.catalog.type, catalogID: entry.catalog.id)
            if let index = byAddon.firstIndex(where: { $0.name == entry.addon.manifest.name }) {
                byAddon[index].sources.append(source)
            } else {
                byAddon.append(SourceGroup(name: entry.addon.manifest.name, sources: [source]))
            }
        }
        sections += byAddon
        return sections
    }

    /// The remembered source while it still exists, else TMDB, else the first addon catalog.
    private var currentSource: BrowseSource {
        let all = options.flatMap(\.sources)
        if let stored = BrowseSource(encoded: storedSource), all.contains(stored) { return stored }
        if all.contains(.tmdbDiscover) { return .tmdbDiscover }
        return all.first(where: \.isAddonCatalog) ?? .continueWatching
    }

    private func sourceMenu(current: BrowseSource) -> some View {
        Menu {
            Picker("Source", selection: Binding(get: { current }, set: { storedSource = $0.encoded ?? "" })) {
                ForEach(options) { group in
                    Section(group.name) {
                        ForEach(group.sources, id: \.self) { source in
                            Text(label(for: source)).tag(source)
                        }
                    }
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(label(for: current)).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.weight(.bold))
            }
        }
        .accessibilityLabel("Source: \(label(for: current))")
    }

    private func label(for source: BrowseSource) -> String {
        switch source {
        case .continueWatching: return "Continue Watching"
        case .traktPaused: return "Trakt · Continue Watching"
        case .traktWatchlist: return "Trakt · Watchlist"
        case .traktCalendar: return "Trakt · Airing Soon"
        case .traktChart, .traktLibrary, .traktList: return "Trakt · \(source.title(in: model))"
        case .simkl, .mdblistWatchlist, .mdblist:
            return "\(source.tag(in: model) ?? "") · \(source.title(in: model))"
        default: return source.title(in: model)
        }
    }
}
