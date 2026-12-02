import SwiftUI
import NextupKit

/// What is already in the connected debrid accounts (Real-Debrid, TorBox, AllDebrid), like the
/// Flutter app's per-service tabs: newest first, searchable, each torrent opening to its files.
struct CloudView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("nextup.cloud.service") private var storedService = ""
    @State private var items: [CloudItem] = []
    @State private var loading = false
    @State private var failure: String?
    @State private var query = ""
    @State private var pendingDelete: CloudItem?

    private var service: DebridService? {
        let configured = model.configuredDebrid
        if let stored = DebridService(rawValue: storedService), configured.contains(stored) { return stored }
        return model.preferredDebrid.flatMap { configured.contains($0) ? $0 : nil } ?? configured.first
    }

    private var cloud: DebridCloud? {
        service.flatMap { DebridFactory.cloud($0, secrets: model.secrets) }
    }

    var body: some View {
        let shown = filtered
        List {
            if let failure {
                Section { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
            ForEach(shown) { item in
                NavigationLink {
                    if let cloud { CloudItemView(cloud: cloud, item: item) }
                } label: {
                    CloudItemRow(item: item)
                }
                .disabled(!item.isReady)
                .contextMenu {
                    Button(role: .destructive) { pendingDelete = item } label: { Label("Delete", systemImage: "trash") }
                }
                .swipeActions {
                    Button(role: .destructive) { pendingDelete = item } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }
        .overlay {
            if service == nil {
                ContentUnavailableView("No Debrid Account", systemImage: "cloud",
                                       description: Text("Add a Real-Debrid, TorBox or AllDebrid key in Settings to see its files here."))
            } else if shown.isEmpty && !loading && failure == nil {
                ContentUnavailableView(query.isEmpty ? "Nothing in the Cloud" : "No Matches", systemImage: "cloud",
                                       description: Text(query.isEmpty ? "Torrents you add to \(service?.displayName ?? "your account") show up here." : "Nothing matches “\(query)”."))
            } else if loading && items.isEmpty {
                ProgressView()
            }
        }
        .searchable(text: $query, prompt: "Filter")
        .navigationTitle(service?.displayName ?? "Cloud")
        .navigationSubtitle(items.isEmpty ? "" : "\(items.count) torrents")
        .toolbar {
            if model.configuredDebrid.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Picker("Service", selection: Binding(get: { service }, set: { storedService = $0?.rawValue ?? "" })) {
                        ForEach(model.configuredDebrid) { Text($0.displayName).tag(DebridService?.some($0)) }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
        .refreshable { await load() }
        .task(id: service) { await load() }
        .confirmationDialog("Delete “\(pendingDelete?.name ?? "")” from \(service?.displayName ?? "the account")?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let item = pendingDelete { delete(item) }
            }
        }
    }

    private var filtered: [CloudItem] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return items }
        return items.filter { item in words.allSatisfy { item.name.lowercased().contains($0) } }
    }

    private func load() async {
        guard let cloud else { items = []; return }
        loading = true
        defer { loading = false }
        do {
            items = try await cloud.cloudItems()
            failure = nil
        } catch {
            Log.error("Cloud list: \(error.localizedDescription)", "cloud")
            failure = error.localizedDescription
        }
    }

    private func delete(_ item: CloudItem) {
        guard let cloud else { return }
        items.removeAll { $0.id == item.id }
        Task {
            do { try await cloud.deleteCloudItem(item) } catch {
                failure = error.localizedDescription
                await load()
            }
        }
    }
}

private struct CloudItemRow: View {
    let item: CloudItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.name.cleanedText).font(.subheadline.weight(.medium)).lineLimit(2)
            HStack(spacing: 10) {
                if let size = Format.bytes(item.bytes) { Text(size) }
                if let added = item.added { Text(added, format: .relative(presentation: .named)) }
                if !item.isReady { Text(item.status.replacingOccurrences(of: "_", with: " ").capitalized) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !item.isReady && item.progress > 0 {
                ProgressView(value: item.progress)
            }
        }
        .padding(.vertical, 2)
    }
}

/// One torrent's files. Videos play or download; anything else can have its link copied.
struct CloudItemView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    let cloud: DebridCloud
    let item: CloudItem
    @State private var files: [CloudFile] = []
    @State private var loading = true
    @State private var working: String?
    @State private var failure: String?
    @State private var showAll = false

    var body: some View {
        let videos = files.filter(\.isVideo)
        let shown = showAll || videos.isEmpty ? files : videos
        List {
            ForEach(shown) { file in
                Button { open(file, download: false) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: file.isVideo ? "play.rectangle" : "doc")
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(file.name.cleanedText).font(.subheadline).lineLimit(3)
                            if let size = Format.bytes(file.bytes) {
                                Text(size).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if working == file.id { ProgressView() }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!file.isVideo || working != nil)
                .contextMenu {
                    if file.isVideo {
                        Button { open(file, download: false) } label: { Label("Play", systemImage: "play") }
                    }
                    Button { open(file, download: true) } label: { Label("Download", systemImage: "arrow.down.circle") }
                    Button { copyLink(file) } label: { Label("Copy Link", systemImage: "link") }
                }
            }
            if !videos.isEmpty && videos.count < files.count {
                Toggle("Show All Files", isOn: $showAll)
            }
        }
        .overlay {
            if loading { ProgressView() }
            else if files.isEmpty { ContentUnavailableView("No Files", systemImage: "doc") }
        }
        .navigationTitle(ReleaseName(item.name).title)
        .navigationSubtitle(Format.bytes(item.bytes) ?? "")
        .task { await load() }
        .alert("Couldn't Open File", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func load() async {
        defer { loading = false }
        do {
            files = try await cloud.cloudFiles(of: item).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func open(_ file: CloudFile, download: Bool) {
        guard working == nil else { return }
        working = file.id
        Task {
            defer { working = nil }
            do {
                async let resolving = cloud.cloudLink(for: file, in: item)
                async let matching = match(file)
                let (resolved, (media, release)) = try await (resolving, matching)
                if download {
                    model.downloads.start(url: resolved.url, item: media, season: release.season, episode: release.episode,
                                          episodeTitle: nil, filename: resolved.filename)
                } else {
                    play?.callAsFunction(PlaybackRequest(url: resolved.url, item: media, season: release.season,
                                                         episode: release.episode, sourceLabel: cloud.service.displayName))
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func copyLink(_ file: CloudFile) {
        Task {
            do { Clipboard.copy(try await cloud.cloudLink(for: file, in: item).url.absoluteString) } catch {
                failure = error.localizedDescription
            }
        }
    }

    /// Names the file after its TMDB title when one matches, so progress, Continue Watching and
    /// Trakt work for cloud files too. Falls back to the cleaned-up release name.
    private func match(_ file: CloudFile) async -> (MediaItem, ReleaseName) {
        var release = ReleaseName(file.name)
        let folder = ReleaseName(item.name)
        if release.season == nil { release.season = folder.season }
        if release.year == nil { release.year = folder.year }
        let kind: MediaKind = release.episode != nil ? .series : .movie
        let fallback = MediaItem(kind: kind, title: release.title, year: release.year)
        guard model.hasTMDB, let results = try? await model.tmdb.search(release.title) else { return (fallback, release) }
        let sameKind = results.filter { $0.kind == kind }
        let best = sameKind.first { release.year == nil || $0.year == release.year } ?? sameKind.first
        return (best ?? fallback, release)
    }
}
