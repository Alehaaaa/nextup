import SwiftUI
import NextupKit

/// The endless, filterable poster grid behind Discover, every row's See All, and the pages a
/// title opens (people, genres, studios, networks, franchises). Filters live in one native
/// toolbar menu; the active ones show as the subtitle.
struct BrowseView: View {
    @Environment(AppModel.self) private var model
    let source: BrowseSource
    /// Discover sets its own title; every other page is named after its source.
    var title: String? = nil

    @State private var items: [MediaItem] = []
    @State private var page = 0
    /// Items the server has returned so far, for addon `skip` paging (before removing repeats).
    @State private var served = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var generation = 0

    // Filters
    @State private var kindFilter: KindFilter = .all
    @State private var sort: TitleSort = .standard
    @State private var addonGenre: String?
    @State private var discover: DiscoverFilter?
    @State private var tmdbGenres: [TMDBRef] = []

    // Headers
    @State private var person: PersonDetail?
    @State private var collection: CollectionDetail?
    @State private var roles: [String: String] = [:]
    /// Captions that replace year and rating (an episode and its air date).
    @State private var captions: [String: String] = [:]

    init(source: BrowseSource, title: String? = nil) {
        self.source = source
        self.title = title
        _discover = State(initialValue: source.initialDiscoverFilter)
    }

    private var displayed: [MediaItem] {
        guard source.sortsLocally else { return items }
        return sort.apply(items.filter { kindFilter.includes($0.kind) })
    }

    var body: some View {
        let shown = displayed
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let person { PersonHeader(person: person) }
                if let collection, !collection.overview.isEmpty {
                    Text(collection.overview).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: 820, alignment: .leading)
                }
                if shown.isEmpty && !isLoading {
                    ContentUnavailableView("Nothing Here", systemImage: "square.grid.2x2",
                                           description: Text(loadError ?? emptyMessage))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
                LazyVGrid(columns: Theme.posterGrid, alignment: .leading, spacing: 22) {
                    ForEach(shown) { item in
                        NavigationLink(value: item) { PosterCard(item: item, caption: caption(for: item)) }
                            .buttonStyle(.plain)
                            .contextMenu { TitleContextMenu(item: item) }
                            .onAppear {
                                if item.id == shown.last?.id { Task { await loadMore() } }
                            }
                    }
                }
                if isLoading && !items.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding()
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical)
        }
        .overlay { if isLoading && items.isEmpty { ProgressView().controlSize(.large) } }
        .navigationTitle(title ?? source.title(in: model))
        .navigationSubtitle(filterSummary)
        .inlineTitle()
        .toolbar {
            if showsTypeMenu { ToolbarItem(placement: .primaryAction) { typeMenu } }
            ToolbarItem(placement: .primaryAction) { sortMenu }
            if hasFilterMenu { ToolbarItem(placement: .primaryAction) { filterMenu } }
        }
        .task(id: ReloadKey(discover: discover, addonGenre: addonGenre, accounts: model.accountsRevision)) { await reload() }
        .task(id: discover?.kind) { await loadGenres() }
        .refreshable { await reload() }
    }

    private struct ReloadKey: Hashable {
        var discover: DiscoverFilter?
        var addonGenre: String?
        var accounts: Int
    }

    private var emptyMessage: String {
        switch source {
        case .continueWatching: return "Titles you start watching show up here."
        case .watchlist, .allWatchlists: return "Add titles to your watchlist from their page or by holding a poster."
        case .favorites: return "Titles you mark as favorites show up here."
        case .traktWatchlist, .traktPaused, .traktCalendar, .traktLibrary:
            return model.trakt.isSignedIn ? "Nothing on Trakt yet." : "Sign in to Trakt in Settings."
        case .recentlyWatched: return "Movies and episodes you finish show up here, with your whole Trakt history."
        default:
            if source.isTMDBDiscover || source == .top10, !model.tmdb.isConfigured { return "Add a TMDB token in Settings to browse." }
            return "No titles match these filters."
        }
    }

    private func caption(for item: MediaItem) -> String? {
        if let caption = captions[item.id] { return caption }
        if let role = roles[item.id], !role.isEmpty {
            return [item.year.map(String.init), role].compactMap { $0 }.joined(separator: " · ")
        }
        return Format.yearAndRating(item)
    }

    // MARK: Filters

    /// Genre, language or runtime changed from the page's start (Type and Sort have their own buttons).
    private var isFiltered: Bool {
        if let discover, let initial = source.initialDiscoverFilter {
            return discover.genreID != initial.genreID || discover.language != initial.language
                || discover.shortRuntime != initial.shortRuntime
        }
        return addonGenre != nil && addonCatalog?.catalog.requiredGenre == nil
    }

    private var filterSummary: String {
        var parts: [String] = []
        if let discover {
            if case .company(let company, _) = source, company.role == "network" {} else {
                parts.append(discover.kind == .movie ? "Movies" : "Shows")
            }
            if let id = discover.genreID, let genre = tmdbGenres.first(where: { $0.id == id }), !isGenrePage { parts.append(genre.name) }
            if let language = discover.language { parts.append(Self.languageName(language)) }
            if discover.shortRuntime && discover.kind == .movie { parts.append("Under 2 Hours") }
            parts.append(discover.sort.title)
        } else {
            if source.mixesKinds && kindFilter != .all { parts.append(kindFilter.title) }
            if let genre = addonGenre ?? addonCatalog?.catalog.requiredGenre { parts.append(genre) }
            if sort != .standard { parts.append(sort.title) }
        }
        return parts.joined(separator: " · ")
    }

    private var isGenrePage: Bool {
        if case .genre = source { return true }
        return false
    }

    private var addonCatalog: (addon: InstalledAddon, catalog: AddonManifest.Catalog)? {
        guard case .addonCatalog(let addonID, let type, let catalogID) = source,
              let found = model.catalog(addonID: addonID, type: type, catalogID: catalogID) else { return nil }
        return (addon: found.0, catalog: found.1)
    }

    private var isNetwork: Bool {
        if case .company(let company, _) = source { return company.role == "network" }
        return false
    }

    private var showsTypeMenu: Bool { discover != nil ? !isNetwork : source.mixesKinds }

    @ViewBuilder
    private var typeMenu: some View {
        if discover != nil {
            ToolbarPickerMenu(title: "Type", systemImage: "rectangle.stack", options: [MediaKind.movie, .series],
                              selection: Binding(get: { discover?.kind ?? .movie }, set: { kind in
                                  discover?.kind = kind
                                  if !isGenrePage { discover?.genreID = nil }
                              }),
                              isActive: discover?.kind != source.initialDiscoverFilter?.kind) { $0 == .movie ? "Movies" : "Shows" }
        } else {
            TypeMenu(selection: $kindFilter)
        }
    }

    @ViewBuilder
    private var sortMenu: some View {
        if discover != nil {
            ToolbarPickerMenu(title: "Sort", systemImage: "arrow.up.arrow.down.circle", options: DiscoverSort.allCases,
                              selection: Binding(get: { discover?.sort ?? .popularity }, set: { discover?.sort = $0 }),
                              isActive: discover?.sort != source.initialDiscoverFilter?.sort) { $0.title }
        } else {
            SortMenu(selection: $sort)
        }
    }

    /// Genre, and on TMDB's own Discover page language and runtime.
    private var hasFilterMenu: Bool {
        if discover != nil { return !isGenrePage || source == .tmdbDiscover }
        return !(addonCatalog?.catalog.genreOptions.isEmpty ?? true)
    }

    private var filterMenu: some View {
        FilterMenu(isActive: isFiltered) {
            if discover != nil {
                if !isGenrePage {
                    Picker("Genre", selection: Binding(get: { discover?.genreID }, set: { discover?.genreID = $0 })) {
                        Text("All Genres").tag(Int?.none)
                        ForEach(tmdbGenres) { Text($0.name).tag(Int?.some($0.id)) }
                    }
                    .pickerStyle(.menu)
                }
                if source == .tmdbDiscover {
                    Picker("Language", selection: Binding(get: { discover?.language }, set: { discover?.language = $0 })) {
                        Text("All Languages").tag(String?.none)
                        ForEach(Self.languages, id: \.self) { Text(Self.languageName($0)).tag(String?.some($0)) }
                    }
                    .pickerStyle(.menu)
                    if discover?.kind == .movie {
                        Toggle("Under Two Hours", isOn: Binding(get: { discover?.shortRuntime ?? false }, set: { discover?.shortRuntime = $0 }))
                    }
                }
            } else if let catalog = addonCatalog?.catalog {
                Picker("Genre", selection: Binding(get: { addonGenre ?? catalog.requiredGenre }, set: { addonGenre = $0 })) {
                    if catalog.requiredGenre == nil { Text("All Genres").tag(String?.none) }
                    ForEach(catalog.genreOptions, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .pickerStyle(.menu)
            }
        }
    }

    /// Original languages offered in the Language filter.
    static let languages = ["en", "es", "fr", "de", "it", "pt", "ja", "ko", "zh", "hi", "ta", "te", "tr", "ru", "pl",
                            "nl", "sv", "da", "no", "fi", "th", "ar", "he", "id"]

    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code
    }

    // MARK: Loading

    private func loadGenres() async {
        guard let kind = discover?.kind, model.tmdb.isConfigured else { return }
        tmdbGenres = (try? await model.tmdb.genres(kind: kind)) ?? []
    }

    private func reload() async {
        generation += 1
        items = []
        page = 0
        served = 0
        hasMore = true
        isLoading = false
        loadError = nil
        await loadMore()
    }

    private func loadMore() async {
        guard hasMore, !isLoading else { return }
        let gen = generation
        isLoading = true
        do {
            let next = page + 1
            let result = try await fetch(page: next)
            guard gen == generation else { return }
            var seen = Set(items.map(\.id))
            let fresh = result.items.filter { seen.insert($0.id).inserted }
            items += fresh
            served += result.items.count
            page = next
            hasMore = result.hasMore && !fresh.isEmpty
        } catch {
            guard gen == generation else { return }
            if !(error is CancellationError) { loadError = error.localizedDescription }
            hasMore = false
        }
        isLoading = false
    }

    private func fetch(page: Int) async throws -> BrowsePage {
        let tmdb = model.tmdb
        switch source {
        case .tmdbDiscover, .genre, .company:
            guard let discover, tmdb.isConfigured else { return BrowsePage(items: [], hasMore: false) }
            return try await tmdb.discover(discover, page: page)
        case .tmdbList(let raw):
            guard let list = TMDBClient.ListKind(rawValue: raw), tmdb.isConfigured else { return BrowsePage(items: [], hasMore: false) }
            return try await tmdb.listPage(list, page: page)
        case .top10:
            guard tmdb.isConfigured else { return BrowsePage(items: [], hasMore: false) }
            return BrowsePage(items: Array(try await tmdb.trendingToday().prefix(10)), hasMore: false)
        case .person(let ref):
            let detail = try await tmdb.person(id: ref.id)
            person = detail
            roles = Dictionary(detail.credits.map { ($0.item.id, $0.role) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: detail.credits.map(\.item), hasMore: false)
        case .collection(let ref):
            let detail = try await tmdb.collection(id: ref.id)
            collection = detail
            return BrowsePage(items: detail.parts, hasMore: false)
        case .addonCatalog:
            guard let found = addonCatalog else { return BrowsePage(items: [], hasMore: false) }
            let metas = try await model.addonClient.catalog(from: found.addon, catalog: found.catalog,
                                                            genre: addonGenre ?? found.catalog.requiredGenre, skip: served)
            return BrowsePage(items: metas.map(\.mediaItem), hasMore: found.catalog.supportsSkip && !metas.isEmpty)
        case .continueWatching:
            return BrowsePage(items: model.continueWatching().map(\.item), hasMore: false)
        case .watchlist:
            return BrowsePage(items: model.watchlist, hasMore: false)
        case .allWatchlists:
            return BrowsePage(items: AppModel.uniqued(model.watchlist + (await model.trackerWatchlists())), hasMore: false)
        case .favorites:
            return BrowsePage(items: model.favorites, hasMore: false)
        case .traktWatchlist:
            return BrowsePage(items: try await model.traktWatchlistItems(), hasMore: false)
        case .traktPaused:
            let entries = try await model.traktContinueWatching()
            captions = Dictionary(entries.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: entries.map(\.item), hasMore: false)
        case .traktCalendar:
            let entries = try await model.traktCalendar()
            captions = Dictionary(entries.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: entries.map(\.item), hasMore: false)
        case .simkl, .mdblistWatchlist, .mdblist, .traktChart, .traktLibrary, .traktList, .traktRelated:
            return try await model.trackerPage(source, served: served, page: page)
        case .recentlyWatched:
            await model.refreshWatchedHistory()
            let entries = await model.recentlyWatchedEntries(limit: 200)
            captions = Dictionary(entries.map { ($0.item.id, $0.caption) }, uniquingKeysWith: { first, _ in first })
            return BrowsePage(items: entries.map(\.item), hasMore: false)
        case .collectionSource(let collectionSource):
            return try await model.collectionPage(collectionSource, page: page, skip: served).page
        }
    }
}

/// Photo, name, what they're known for, dates, biography and a Known For row above a person's credits.
private struct PersonHeader: View {
    let person: PersonDetail
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                ArtworkImage(url: person.ref.imageURL)
                    .frame(width: 110, height: 165)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text(person.ref.name).font(.title2.weight(.bold))
                    if let known = person.knownFor { Text(known).font(.subheadline).foregroundStyle(.secondary) }
                    ForEach(facts, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            if !person.biography.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(person.biography)
                        .font(.subheadline)
                        .lineLimit(expanded ? nil : 4)
                    Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                }
                .frame(maxWidth: 820, alignment: .leading)
            }
            if !person.knownForCredits.isEmpty {
                PosterRail(title: "Known For", items: person.knownForCredits) { credit in
                    NavigationLink(value: credit.item) {
                        PosterCard(item: credit.item, caption: [credit.item.year.map(String.init), credit.role.isEmpty ? nil : credit.role]
                            .compactMap { $0 }.joined(separator: " · "))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { TitleContextMenu(item: credit.item) }
                }
                // The page already insets its content; the row runs edge to edge like every other row.
                .padding(.horizontal, -Theme.gutter)
                .padding(.vertical, 4)
            }
            Text("Credits").font(.title3.weight(.bold))
        }
    }

    private var facts: [String] {
        var lines: [String] = []
        if let birthday = person.birthday {
            var line = "Born " + birthday.formatted(date: .long, time: .omitted)
            if let place = person.placeOfBirth, !place.isEmpty { line += " in \(place)" }
            lines.append(line)
        }
        if let deathday = person.deathday { lines.append("Died " + deathday.formatted(date: .long, time: .omitted)) }
        return lines
    }
}
