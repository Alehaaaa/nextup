import SwiftUI
import UniformTypeIdentifiers
import NextupKit

extension AppModel {
    /// The installed addon a collection source names, by manifest id (or by its address).
    func addon(for source: CollectionSource) -> (InstalledAddon, AddonManifest.Catalog)? {
        guard source.isAddon,
              let addon = addons.first(where: { $0.enabled && ($0.manifest.id == source.addonID || $0.manifestURL.absoluteString == source.addonID) }),
              let catalog = addon.manifest.catalogs.first(where: { $0.id == source.catalogID && $0.type == source.type })
                ?? addon.manifest.catalogs.first(where: { $0.id == source.catalogID }) else { return nil }
        return (addon, catalog)
    }

    func label(for source: CollectionSource) -> String {
        if let title = source.title { return title }
        if let found = addon(for: source) {
            let name = found.1.name ?? found.1.id.capitalized
            return source.genre.map { "\(name) · \($0)" } ?? name
        }
        return source.isAddon ? source.catalogID.capitalized : "TMDB"
    }

    /// One page of a collection list. `skip` is how many titles were already served (addons page by count).
    func collectionPage(_ source: CollectionSource, page: Int, skip: Int) async throws -> (page: BrowsePage, served: Int) {
        switch source.provider {
        case "addon":
            guard let found = addon(for: source) else { return (BrowsePage(items: [], hasMore: false), 0) }
            let (addon, catalog) = found
            let metas = try await addonClient.catalog(from: addon, catalog: catalog, genre: source.genre ?? catalog.requiredGenre, skip: skip)
            return (BrowsePage(items: metas.map(\.mediaItem), hasMore: catalog.supportsSkip && !metas.isEmpty), metas.count)
        case "tmdb":
            guard tmdb.isConfigured else { return (BrowsePage(items: [], hasMore: false), 0) }
            let result = try await tmdb.collectionSourcePage(source, page: page)
            return (result, result.items.count)
        default:
            return (BrowsePage(items: [], hasMore: false), 0)
        }
    }
}

/// A collection folder's tile on Home: its cover art, with the title unless the art carries it.
struct FolderCard: View {
    let folder: CollectionFolder

    var body: some View {
        let width: CGFloat
        let height: CGFloat
        switch folder.shape {
        case .landscape: width = Theme.railWideWidth; height = width / Theme.wideAspect
        case .portrait: width = Theme.railPosterWidth; height = width / Theme.posterAspect
        case .square: width = Theme.railPosterWidth * 1.2; height = width
        }
        return ArtworkImage(url: folder.coverURL)
            .frame(width: width, height: height)
            .overlay {
                if folder.coverURL == nil, let emoji = folder.coverEmoji {
                    Text(emoji).font(.system(size: height * 0.4))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !folder.hideTitle || folder.coverURL == nil {
                    Text(folder.title)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(2)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
                        .foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityLabel(folder.title)
    }
}

/// An opened folder: one row per list, each with See All.
struct CollectionFolderView: View {
    let folder: CollectionFolder

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                ForEach(folder.sources, id: \.key) { source in
                    CollectionSourceRow(source: source)
                }
            }
            .padding(.vertical)
        }
        .overlay {
            if folder.sources.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder", description: Text("This folder has no lists."))
            }
        }
        .navigationTitle(folder.title)
    }
}

private struct CollectionSourceRow: View {
    @Environment(AppModel.self) private var model
    let source: CollectionSource
    @State private var items: [MediaItem] = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !items.isEmpty {
                let landscape = model.preferences.landscapeCards
                PosterRail(title: model.label(for: source), items: items, seeAll: .collectionSource(source), tag: nil, onReachEnd: nil) { item in
                    NavigationLink(value: item) {
                        if landscape {
                            WideCard(item: item, caption: Format.yearAndRating(item))
                        } else {
                            PosterCard(item: item, caption: Format.yearAndRating(item))
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { TitleContextMenu(item: item) }
                }
            }
        }
        .task {
            guard !loaded else { return }
            loaded = true
            do { items = try await model.collectionPage(source, page: 1, skip: 0).page.items }
            catch { Log.error("Collection list \(model.label(for: source)): \(Log.describe(error))", "home") }
        }
    }
}

/// Settings → Home → Collections: import Nuvio, Xperience or Flutter app collection files.
struct CollectionsSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var importingFile = false
    @State private var working = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                ForEach(model.preferences.collections) { collection in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(collection.title)
                        Text("\(collection.folders.count) folders · \(collection.folders.reduce(0) { $0 + $1.sources.count }) lists")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { model.preferences.collections.remove(atOffsets: $0) }
                .onMove { model.preferences.collections.move(fromOffsets: $0, toOffset: $1) }
                if model.preferences.collections.isEmpty {
                    Text("No collections yet.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Collections")
            } footer: {
                Text("Each collection is a Home row of folders. Turn rows on or off and reorder them in Home Rows.")
            }
            Section {
                TextField("Address of a collections file", text: $address)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                Button("Import from Address") { importAddress() }
                    .disabled(URL(string: address.trimmingCharacters(in: .whitespaces))?.scheme == nil || working)
                Button("Import File…") { importingFile = true }
                Button("Paste from Clipboard") { importPasted() }
            } header: {
                Text("Import")
            } footer: {
                if let message { Text(message) } else {
                    Text("Works with Nuvio, Xperience and Nextup collection exports. Importing a collection again replaces it.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Collections")
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.json, .plainText]) { result in
            switch result {
            case .success(let url):
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do { ingest(try Data(contentsOf: url)) } catch { message = error.localizedDescription }
            case .failure(let error):
                message = error.localizedDescription
            }
        }
    }

    private func importAddress() {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)) else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let (data, response) = try await HTTPClient.shared.data("GET", url, timeout: 30)
                guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode, "") }
                ingest(data)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func importPasted() {
        guard let text = Clipboard.string, !text.isEmpty else { message = "The clipboard is empty."; return }
        ingest(Data(text.utf8))
    }

    private func ingest(_ data: Data) {
        do {
            let found = try CollectionParser.parse(data)
            var all = model.preferences.collections
            for collection in found {
                if let index = all.firstIndex(where: { $0.id == collection.id }) { all[index] = collection } else { all.append(collection) }
            }
            model.preferences.collections = all
            let folders = found.reduce(0) { $0 + $1.folders.count }
            message = "Imported \(found.count) collection\(found.count == 1 ? "" : "s") with \(folders) folders."
        } catch {
            message = error.localizedDescription
        }
    }
}
