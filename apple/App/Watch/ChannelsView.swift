import SwiftUI
import NextupKit

// MARK: Stremio TV

/// One addon catalog (or one genre of it) as an always-on channel.
struct CatalogChannel: Identifiable, Hashable {
    let addon: InstalledAddon
    let catalog: AddonManifest.Catalog
    let genre: String?

    var id: String { "\(addon.id):\(catalog.type):\(catalog.id):\(genre ?? "")" }
    var name: String {
        let base = catalog.name ?? catalog.id.capitalized
        return genre.map { "\(base) · \($0)" } ?? base
    }
}

/// What each channel can play, loaded once per launch.
@MainActor
@Observable
final class ChannelGuide {
    static let shared = ChannelGuide()
    private(set) var lineups: [String: [MediaItem]] = [:]
    @ObservationIgnored private var loading: Set<String> = []

    func load(_ channel: CatalogChannel, client: AddonClient) async {
        guard lineups[channel.id] == nil, loading.insert(channel.id).inserted else { return }
        defer { loading.remove(channel.id) }
        let metas = (try? await client.catalog(from: channel.addon, catalog: channel.catalog, genre: channel.genre)) ?? []
        lineups[channel.id] = metas.map(\.mediaItem)
    }
}

/// The Flutter app's Stremio TV: every addon catalog becomes a channel whose title on air changes
/// on a schedule, the same for everyone. Tap a channel to tune in.
struct StremioTVView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    @AppStorage("nextup.stremiotv.genres") private var genreChannels = true
    @State private var tuner = Tuner()
    @State private var guide = ChannelGuide.shared
    @State private var now = Date()

    private struct ChannelSection: Identifiable {
        let name: String
        var channels: [CatalogChannel]
        var id: String { name }
    }

    private var sections: [ChannelSection] {
        var result: [ChannelSection] = []
        for entry in model.browsableCatalogs {
            var channels = [CatalogChannel(addon: entry.addon, catalog: entry.catalog, genre: nil)]
            if genreChannels {
                channels += entry.catalog.genreOptions.map { CatalogChannel(addon: entry.addon, catalog: entry.catalog, genre: $0) }
            }
            if let index = result.firstIndex(where: { $0.name == entry.addon.manifest.name }) {
                result[index].channels += channels
            } else {
                result.append(ChannelSection(name: entry.addon.manifest.name, channels: channels))
            }
        }
        return result
    }

    var body: some View {
        let sections = self.sections
        List {
            ForEach(sections) { section in
                Section(section.name) {
                    ForEach(section.channels) { channel in
                        row(channel)
                    }
                }
            }
        }
        .overlay {
            if sections.isEmpty {
                ContentUnavailableView("No Channels", systemImage: "dot.radiowaves.left.and.right",
                                       description: Text("Install an addon with catalogs, such as Cinemeta, to get channels."))
            }
        }
        .navigationTitle("Stremio TV")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Toggle("Genre Channels", isOn: $genreChannels)
                    Picker("Change Title Every", selection: Binding(get: { model.preferences.channelSlotMinutes },
                                                                    set: { model.preferences.channelSlotMinutes = $0 })) {
                        ForEach([30, 60, 90, 120, 180], id: \.self) { Text("\($0) Minutes").tag($0) }
                    }
                    .pickerStyle(.menu)
                } label: {
                    Label("Options", systemImage: "ellipsis")
                }
                .menuActionDismissBehavior(.disabled)
            }
        }
        .task {
            // Keep "now playing" current while the page is open.
            while !Task.isCancelled {
                let end = ChannelSchedule.slotEnd(date: Date(), slotMinutes: model.preferences.channelSlotMinutes)
                try? await Task.sleep(for: .seconds(max(5, end.timeIntervalSinceNow + 1)))
                now = Date()
            }
        }
        .tunerAlert(tuner)
    }

    private func onAir(_ channel: CatalogChannel) -> MediaItem? {
        guard let lineup = guide.lineups[channel.id], !lineup.isEmpty else { return nil }
        let index = ChannelSchedule.index(channelID: channel.id, count: lineup.count, date: now,
                                          slotMinutes: model.preferences.channelSlotMinutes)
        return lineup[index]
    }

    private func row(_ channel: CatalogChannel) -> some View {
        let item = onAir(channel)
        return Button { tune(channel, item: item) } label: {
            HStack(spacing: 12) {
                AsyncImage(url: item?.backdropURL ?? item?.posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(.quaternary)
                }
                .frame(width: 96, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if let item {
                        Text("Now: \(item.title)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    } else if guide.lineups[channel.id] != nil {
                        Text("Nothing on").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("Loading…").font(.subheadline).foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 0)
                if tuner.working == channel.id { ProgressView() }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item == nil)
        .contextMenu {
            if let item {
                Button { tune(channel, item: guide.lineups[channel.id]?.filter { $0.id != item.id }.randomElement()) } label: {
                    Label("Play Something Else", systemImage: "shuffle")
                }
            }
        }
        .task { await guide.load(channel, client: model.addonClient) }
    }

    private func tune(_ channel: CatalogChannel, item: MediaItem?) {
        guard let item else { return }
        tuner.tune(channel.id, {
            if item.kind == .series {
                guard let episode = await model.randomEpisode(of: item) else { throw AppModel.ResolveError.nothingPlayable }
                var request = try await model.playbackRequest(for: item, episode: episode)
                request.sourceLabel = channel.name
                return request
            }
            let resolved = try await model.autoResolve(SourceTarget(item: item))
            return PlaybackRequest(url: resolved.url, item: item, sourceLabel: channel.name)
        }, play: play)
    }
}

// MARK: Nextup TV

/// The Flutter app's Nextup TV: channels made of keywords. Tuning in searches the torrent
/// providers for one of them and plays a random well-seeded result through the debrid service.
struct KeywordTVView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    @State private var tuner = Tuner()
    @State private var editing: KeywordChannel?
    @State private var adding = false

    private var problem: String? {
        if model.activeDebrid == nil { return "Connect Real-Debrid, TorBox or AllDebrid in Settings to play channels." }
        if !model.providers.enabledEngines.contains(where: \.keywordSearch) {
            return "Turn on a provider that searches by name, such as The Pirate Bay or Knaben, in Settings → Providers."
        }
        return nil
    }

    var body: some View {
        let channels = model.preferences.keywordChannels
        List {
            if let problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
            ForEach(channels) { channel in
                Button { tune(channel) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(channel.name).font(.headline)
                            Text(channel.keywords.joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        if tuner.working == channel.id.uuidString { ProgressView() }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(problem != nil)
                .contextMenu {
                    Button { editing = channel } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) {
                        model.preferences.keywordChannels.removeAll { $0.id == channel.id }
                    } label: { Label("Delete", systemImage: "trash") }
                }
            }
            .onDelete { model.preferences.keywordChannels.remove(atOffsets: $0) }
            .onMove { model.preferences.keywordChannels.move(fromOffsets: $0, toOffset: $1) }
        }
        .overlay {
            if channels.isEmpty {
                ContentUnavailableView {
                    Label("No Channels", systemImage: "sparkles.tv")
                } description: {
                    Text("Make a channel from a few keywords, like “nature documentary, planet earth”.")
                } actions: {
                    Button("New Channel") { adding = true }.buttonStyle(.glassProminent)
                }
            }
        }
        .navigationTitle("Nextup TV")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Label("New Channel", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $adding) { KeywordChannelEditor(channel: nil) }
        .sheet(item: $editing) { KeywordChannelEditor(channel: $0) }
        .tunerAlert(tuner)
    }

    private func tune(_ channel: KeywordChannel) {
        tuner.tune(channel.id.uuidString, {
            for keyword in channel.keywords.shuffled().prefix(3) {
                let found = await model.providers.search(TorrentQuery(keyword: keyword)).results
                let candidates = found
                    .filter { ($0.seeders ?? 0) > 0 && ($0.sizeBytes ?? Int64.max) > 150_000_000 }
                    .shuffled()
                for result in candidates.prefix(4) {
                    let release = ReleaseName(result.name)
                    let item = MediaItem(kind: release.episode == nil ? .movie : .series, title: release.title, year: release.year)
                    let target = SourceTarget(item: item, season: release.season, episode: release.episode)
                    if let resolved = try? await model.resolve(result.stream, for: target) {
                        return PlaybackRequest(url: resolved.url, item: item, season: release.season, episode: release.episode,
                                               sourceLabel: channel.name)
                    }
                }
            }
            throw AppModel.ResolveError.nothingPlayable
        }, play: play)
    }
}

private struct KeywordChannelEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let channel: KeywordChannel?
    @State private var name = ""
    @State private var keywords = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                } footer: {
                    Text("Leave empty to use the first keyword.")
                }
                Section {
                    TextField("Keywords", text: $keywords, prompt: Text("nature documentary, planet earth"), axis: .vertical)
                        .lineLimit(2...5)
                } footer: {
                    Text("Separate keywords with commas. Each time you tune in, one of them is searched.")
                }
            }
            .formStyle(.grouped)
            .autocorrectionDisabled()
            .navigationTitle(channel == nil ? "New Channel" : "Edit Channel")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(KeywordChannel.keywords(from: keywords).isEmpty)
                }
            }
            .onAppear {
                name = channel?.name ?? ""
                keywords = channel?.keywords.joined(separator: ", ") ?? ""
            }
        }
    }

    private func save() {
        let words = KeywordChannel.keywords(from: keywords)
        guard let first = words.first else { return }
        let title = name.trimmingCharacters(in: .whitespaces)
        var updated = channel ?? KeywordChannel(name: "", keywords: [])
        updated.name = title.isEmpty ? first.capitalized : title
        updated.keywords = words
        if let index = model.preferences.keywordChannels.firstIndex(where: { $0.id == updated.id }) {
            model.preferences.keywordChannels[index] = updated
        } else {
            model.preferences.keywordChannels.append(updated)
        }
        dismiss()
    }
}
