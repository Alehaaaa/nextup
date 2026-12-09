import SwiftUI
import UniformTypeIdentifiers
import NextupKit

/// The whole watchlist, opened from its Home row: a poster grid with Type, Service and Sort
/// buttons, and an Edit mode where the same grid's posters are dragged into your own order
/// ("My Order") or removed.
struct WatchlistView: View {
    @Environment(AppModel.self) private var model
    /// Also shows Trakt's watchlist, Simkl's Plan to Watch and MDBList's watchlist (One Watchlist Row).
    var includesTrackers = false

    @AppStorage("nextup.watchlist.sort") private var sort: TitleSort = .standard
    @AppStorage("nextup.watchlist.kind") private var kindFilter: KindFilter = .all
    @State private var service: Service = .all
    @State private var isLoading = false
    @State private var editing = false
    /// This device's watchlist while editing; saved on Done, so a drag doesn't sync every step.
    @State private var order: [MediaItem] = []
    @State private var dragging: MediaItem?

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
            return AppModel.uniqued(model.watchlist + model.connectedWatchlistServices.flatMap { model.remoteWatchlists[$0] ?? [] })
        case .device: return model.watchlist
        case .trakt: return model.remoteWatchlists[.trakt] ?? []
        case .simkl: return model.remoteWatchlists[.simkl] ?? []
        case .mdblist: return model.remoteWatchlists[.mdblist] ?? []
        }
    }

    private var displayed: [MediaItem] {
        sort.apply(unsorted.filter { kindFilter.includes($0.kind) })
    }

    var body: some View {
        grid
        .navigationTitle("Watchlist")
        .navigationSubtitle(editing ? "Drag to reorder" : subtitle)
        .inlineTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(editing ? "Done" : "Edit") {
                    withAnimation {
                        if editing {
                            commitOrder()
                        } else {
                            // The order being set is the one the grid shows afterwards.
                            sort = .standard
                            order = model.watchlist
                        }
                        editing.toggle()
                    }
                }
                .disabled(!editing && model.watchlist.isEmpty)
            }
            if !editing {
                ToolbarItem(placement: .primaryAction) { TypeMenu(selection: $kindFilter) }
                ToolbarItem(placement: .primaryAction) { SortMenu(selection: $sort, standardTitle: "My Order") }
                if !services.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        ToolbarPickerMenu(title: "Service", systemImage: "line.3.horizontal.decrease.circle", options: services,
                                          selection: $service, isActive: service != .all) { $0.title }
                    }
                }
            }
        }
        .task(id: model.accountsRevision) { await loadTrackers(force: false) }
        .onDisappear { if editing { commitOrder(); editing = false } }
        .onChange(of: services) { _, available in
            if !available.isEmpty, !available.contains(service) { service = .all }
        }
    }

    // MARK: Grid

    private var grid: some View {
        let shown = editing ? order : displayed
        return ScrollView {
            if shown.isEmpty && !isLoading {
                ContentUnavailableView("Nothing Here", systemImage: "bookmark", description: Text(emptyMessage))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            }
            LazyVGrid(columns: Theme.posterGrid, alignment: .leading, spacing: 22) {
                ForEach(shown) { item in
                    if editing { editableCard(item) } else { card(item) }
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical)
        }
        .overlay { if isLoading && shown.isEmpty { ProgressView().controlSize(.large) } }
        .refreshable { await loadTrackers(force: true) }
    }

    private func card(_ item: MediaItem) -> some View {
        NavigationLink(value: item) {
            PosterCard(item: item, caption: Format.yearAndRating(item), showsTitle: !model.preferences.hideCardTitles)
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

    private var emptyMessage: String {
        if !unsorted.isEmpty { return "No titles match these filters." }
        switch service {
        case .all, .device: return "Add titles to your watchlist from their page or by holding a poster."
        default: return "Nothing on your \(service.title) watchlist."
        }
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

    /// The same poster, with a remove button, that drags to a new place. Trackers' titles keep
    /// their own order, so only this device's watchlist is shown while editing.
    private func editableCard(_ item: MediaItem) -> some View {
        PosterCard(item: item, caption: Format.yearAndRating(item), showsTitle: !model.preferences.hideCardTitles)
            .overlay(alignment: .topLeading) {
                Button {
                    withAnimation { order.removeAll { $0.id == item.id } }
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                }
                .buttonStyle(.plain)
                .offset(x: -8, y: -8)
                .accessibilityLabel("Remove \(item.title)")
            }
            .opacity(dragging?.id == item.id ? 0.5 : 1)
            .onDrag {
                dragging = item
                return NSItemProvider(object: item.id as NSString)
            }
            .onDrop(of: [UTType.text], delegate: ReorderDrop(target: item, order: $order, dragging: $dragging))
    }

    private func commitOrder() {
        dragging = nil
        guard order.map(\.id) != model.watchlist.map(\.id) else { return }
        let kept = Set(order.map(\.id))
        let removed = model.watchlist.filter { !kept.contains($0.id) }
        model.watchlist = order
        // A title removed here leaves the trackers' watchlists too, like the bookmark.
        for item in removed { model.syncRemoteWatchlists(item, adding: false) }
    }

    // MARK: Filters

    private var subtitle: String {
        let count = displayed.count
        var parts = [count == 1 ? "1 Title" : "\(count) Titles"]
        if service != .all { parts.append(service.title) }
        if kindFilter != .all { parts.append(kindFilter.title) }
        if sort != .standard { parts.append(sort.title) }
        return parts.joined(separator: " · ")
    }

    // MARK: Loading

    /// The trackers' lists live in the model, so the bookmark and this page agree.
    private func loadTrackers(force: Bool) async {
        guard includesTrackers else { return }
        isLoading = true
        await model.refreshRemoteWatchlists(maxAge: force ? 0 : 300)
        isLoading = false
    }
}

/// Moves the dragged poster into the place of the one it's over, so the grid reflows live.
private struct ReorderDrop: DropDelegate {
    let target: MediaItem
    @Binding var order: [MediaItem]
    @Binding var dragging: MediaItem?

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging.id != target.id,
              let from = order.firstIndex(where: { $0.id == dragging.id }),
              let to = order.firstIndex(where: { $0.id == target.id }) else { return }
        withAnimation { order.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
