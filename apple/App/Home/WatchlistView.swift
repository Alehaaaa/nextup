import SwiftUI
import NextupKit

/// The whole watchlist, opened from its Home row: a poster grid with Type, Service and Sort
/// filters in one toolbar menu, and an Edit list to drag this device's titles into your own
/// order ("My Order") or remove them.
struct WatchlistView: View {
    @Environment(AppModel.self) private var model
    /// Also shows Trakt's watchlist, Simkl's Plan to Watch and MDBList's watchlist (One Watchlist Row).
    var includesTrackers = false

    @AppStorage("nextup.watchlist.sort") private var sort: TitleSort = .standard
    @AppStorage("nextup.watchlist.kind") private var kindFilter: KindFilter = .all
    @State private var service: Service = .all
    @State private var tracked: [Service: [MediaItem]] = [:]
    @State private var isLoading = false
    @State private var editing = false

    /// Where a watchlist title comes from.
    enum Service: String, CaseIterable, Identifiable {
        case all, device, trakt, simkl, mdblist
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "All Services"
            case .device: return "Nextup"
            case .trakt: return "Trakt"
            case .simkl: return "Simkl"
            case .mdblist: return "MDBList"
            }
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: Theme.railPosterWidth, maximum: Theme.railPosterWidth + 40), spacing: 16)]
    }

    /// Services offered in the filter: this device's list, then each connected tracker.
    private var services: [Service] {
        guard includesTrackers else { return [] }
        var list: [Service] = [.all, .device]
        if model.trakt.isSignedIn { list.append(.trakt) }
        if model.simkl.isSignedIn { list.append(.simkl) }
        if model.mdblist.isConfigured { list.append(.mdblist) }
        return list
    }

    private var unsorted: [MediaItem] {
        switch service {
        case .all:
            guard includesTrackers else { return model.watchlist }
            // This device's list first, in its own order, then each tracker's titles not already in it.
            return AppModel.uniqued(model.watchlist + (tracked[.trakt] ?? []) + (tracked[.simkl] ?? []) + (tracked[.mdblist] ?? []))
        case .device: return model.watchlist
        default: return tracked[service] ?? []
        }
    }

    private var displayed: [MediaItem] {
        sort.apply(unsorted.filter { kindFilter.includes($0.kind) })
    }

    var body: some View {
        Group {
            if editing { editList } else { grid }
        }
        .navigationTitle("Watchlist")
        .navigationSubtitle(editing ? "My Order" : subtitle)
        .inlineTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(editing ? "Done" : "Edit") {
                    withAnimation {
                        // The order being set is the one the grid shows afterwards.
                        if !editing { sort = .standard }
                        editing.toggle()
                    }
                }
                .disabled(!editing && model.watchlist.isEmpty)
            }
            if !editing {
                ToolbarItem(placement: .primaryAction) { filterMenu }
            }
        }
        .task(id: model.accountsRevision) { await loadTrackers() }
        .onChange(of: services) { _, available in
            if !available.isEmpty, !available.contains(service) { service = .all }
        }
    }

    // MARK: Grid

    private var grid: some View {
        let shown = displayed
        return ScrollView {
            if shown.isEmpty && !isLoading {
                ContentUnavailableView("Nothing Here", systemImage: "bookmark", description: Text(emptyMessage))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                ForEach(shown) { item in
                    NavigationLink(value: item) {
                        PosterCard(item: item, caption: caption(for: item), showsTitle: !model.preferences.hideCardTitles)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        TitleContextMenu(item: item)
                        if sort == .standard, let index = model.watchlist.firstIndex(where: { $0.id == item.id }) {
                            Section {
                                if index > 0 {
                                    Button { move(item, toTop: true) } label: { Label("Move to Top", systemImage: "arrow.up.to.line") }
                                }
                                if index < model.watchlist.count - 1 {
                                    Button { move(item, toTop: false) } label: { Label("Move to Bottom", systemImage: "arrow.down.to.line") }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical)
        }
        .overlay { if isLoading && shown.isEmpty { ProgressView().controlSize(.large) } }
        .refreshable { await loadTrackers() }
    }

    private var emptyMessage: String {
        if !unsorted.isEmpty { return "No titles match these filters." }
        switch service {
        case .all, .device: return "Add titles to your watchlist from their page or by holding a poster."
        default: return "Nothing on your \(service.title) watchlist."
        }
    }

    private func caption(for item: MediaItem) -> String {
        [item.year.map(String.init), item.rating.map { String(format: "★ %.1f", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func move(_ item: MediaItem, toTop: Bool) {
        guard let index = model.watchlist.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation {
            var list = model.watchlist
            let moved = list.remove(at: index)
            if toTop { list.insert(moved, at: 0) } else { list.append(moved) }
            model.watchlist = list
        }
    }

    // MARK: Edit

    /// This device's watchlist as a plain list: drag to reorder, swipe or delete to remove.
    /// Trackers' lists keep their own order, so they aren't shown here.
    private var editList: some View {
        List {
            Section {
                ForEach(model.watchlist) { item in
                    HStack(spacing: 12) {
                        ArtworkImage(url: item.posterURL)
                            .frame(width: 40, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).lineLimit(1)
                            Text([item.kind == .movie ? "Movie" : "Show", item.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        #if os(macOS)
                        Button(role: .destructive) {
                            model.watchlist.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove from Watchlist")
                        #endif
                    }
                }
                .onMove { model.watchlist.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { model.watchlist.remove(atOffsets: $0) }
            } footer: {
                Text(includesTrackers
                     ? "Drag titles to set your order. Titles from Trakt, Simkl and MDBList follow in their own order."
                     : "Drag titles to set your order.")
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
    }

    // MARK: Filters

    private var isFiltered: Bool { kindFilter != .all || sort != .standard || service != .all }

    private var subtitle: String {
        let count = displayed.count
        var parts = [count == 1 ? "1 Title" : "\(count) Titles"]
        if service != .all { parts.append(service.title) }
        if kindFilter != .all { parts.append(kindFilter.title) }
        if sort != .standard { parts.append(sort.title) }
        return parts.joined(separator: " · ")
    }

    private var filterMenu: some View {
        Menu {
            Picker("Type", selection: $kindFilter) {
                ForEach(KindFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            if !services.isEmpty {
                Picker("Service", selection: $service) {
                    ForEach(services) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            }
            Picker("Sort", selection: $sort) {
                ForEach(TitleSort.allCases) { option in
                    Text(option == .standard ? "My Order" : option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
        } label: {
            Label("Filter", systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .menuActionDismissBehavior(.disabled)
    }

    // MARK: Loading

    /// Each tracker on its own, so the Service filter can show one; a tracker that fails is left out.
    private func loadTrackers() async {
        guard includesTrackers else { return }
        isLoading = true
        let lists = await model.trackerWatchlistsByService()
        tracked = [.trakt: lists.trakt, .simkl: lists.simkl, .mdblist: lists.mdblist]
        isLoading = false
    }
}
