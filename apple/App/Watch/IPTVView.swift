import SwiftUI
import NextupKit

/// Live TV from M3U and Xtream playlists: channels grouped by category, searchable, tap to watch.
struct IPTVView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.play) private var play
    @AppStorage("nextup.iptv.playlist") private var storedPlaylist = ""
    @AppStorage("nextup.iptv.group") private var group = ""
    @State private var channels: [IPTVChannel] = []
    @State private var loading = false
    @State private var failure: String?
    @State private var query = ""
    @State private var adding = false

    private var playlists: [IPTVPlaylist] { model.preferences.iptvPlaylists }

    private var playlist: IPTVPlaylist? {
        playlists.first { $0.id.uuidString == storedPlaylist } ?? playlists.first
    }

    var body: some View {
        let groups = orderedGroups
        let shown = filtered
        List {
            if let failure {
                Section { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
            ForEach(shown) { channel in
                Button { watch(channel) } label: { ChannelRow(channel: channel) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { Clipboard.copy(channel.url.absoluteString) } label: { Label("Copy Stream Address", systemImage: "link") }
                    }
            }
        }
        .overlay {
            if playlist == nil {
                ContentUnavailableView {
                    Label("No Playlists", systemImage: "tv")
                } description: {
                    Text("Add an M3U address or an Xtream Codes login to watch live channels.")
                } actions: {
                    Button("Add Playlist") { adding = true }.buttonStyle(.glassProminent)
                }
            } else if loading && channels.isEmpty {
                ProgressView("Loading channels…")
            } else if shown.isEmpty && failure == nil && !loading {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Channels")
        .navigationTitle(playlist?.name ?? "Live TV")
        .navigationSubtitle(channels.isEmpty ? "" : "\(shown.count) channels")
        .toolbar {
            if playlist != nil {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if groups.count > 1 {
                            Picker("Category", selection: $group) {
                                Text("All Categories").tag("")
                                ForEach(groups, id: \.self) { Text($0).tag($0) }
                            }
                            .pickerStyle(.menu)
                        }
                        if playlists.count > 1 {
                            Picker("Playlist", selection: Binding(get: { playlist?.id.uuidString ?? "" }, set: { storedPlaylist = $0; group = "" })) {
                                ForEach(playlists) { Text($0.name).tag($0.id.uuidString) }
                            }
                            .pickerStyle(.menu)
                        }
                        Section {
                            Button { adding = true } label: { Label("Add Playlist", systemImage: "plus") }
                            NavigationLink { IPTVPlaylistsView() } label: { Label("Manage Playlists", systemImage: "list.bullet") }
                        }
                    } label: {
                        Label("Filter", systemImage: group.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .menuActionDismissBehavior(.disabled)
                }
            }
        }
        .sheet(isPresented: $adding) { AddPlaylistView() }
        .refreshable { await load(force: true) }
        .task(id: playlist) { await load(force: false) }
    }

    private var orderedGroups: [String] {
        var seen = Set<String>()
        return channels.compactMap { seen.insert($0.group).inserted ? $0.group : nil }
    }

    private var filtered: [IPTVChannel] {
        let words = query.lowercased().split(separator: " ")
        return channels.filter { channel in
            (group.isEmpty || channel.group == group)
                && (words.isEmpty || words.allSatisfy { channel.name.lowercased().contains($0) || channel.group.lowercased().contains($0) })
        }
    }

    private func load(force: Bool) async {
        guard let playlist else { channels = []; return }
        if !force, let cached = IPTVCache.shared.channels[playlist.id] { channels = cached; return }
        guard let url = URL(string: playlist.url) else { failure = "This playlist address is not valid."; return }
        loading = true
        defer { loading = false }
        do {
            let (data, response) = try await HTTPClient.shared.data("GET", url, timeout: 60)
            guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode, "") }
            // Big playlists take a moment to read, so off the main thread.
            let parsed = await Task.detached(priority: .userInitiated) {
                M3UParser.parse(String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
            }.value
            IPTVCache.shared.channels[playlist.id] = parsed
            channels = parsed
            if !group.isEmpty, !parsed.contains(where: { $0.group == group }) { group = "" }
            failure = parsed.isEmpty ? "This playlist has no channels." : nil
        } catch {
            Log.error("IPTV playlist: \(Log.describe(error))", "iptv")
            failure = error.localizedDescription
        }
    }

    private func watch(_ channel: IPTVChannel) {
        let item = MediaItem(kind: .movie, title: channel.name, posterURL: channel.logo)
        play?.callAsFunction(PlaybackRequest(url: channel.url, item: item, sourceLabel: channel.group))
    }
}

/// Parsed playlists for this launch, so going back and forth doesn't download them again.
@MainActor
final class IPTVCache {
    static let shared = IPTVCache()
    var channels: [UUID: [IPTVChannel]] = [:]
}

private struct ChannelRow: View {
    let channel: IPTVChannel

    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: channel.logo) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "tv").foregroundStyle(.secondary)
            }
            .frame(width: 44, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.name).font(.body).lineLimit(1)
                Text(channel.group).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

struct IPTVPlaylistsView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        List {
            ForEach(model.preferences.iptvPlaylists) { playlist in
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                    Text(URL(string: playlist.url)?.host() ?? playlist.url).font(.caption).foregroundStyle(.secondary)
                }
            }
            .onDelete { model.preferences.iptvPlaylists.remove(atOffsets: $0) }
            .onMove { model.preferences.iptvPlaylists.move(fromOffsets: $0, toOffset: $1) }
        }
        .navigationTitle("Playlists")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Label("Add Playlist", systemImage: "plus") }
            }
            #if os(iOS)
            ToolbarItem(placement: .secondaryAction) { EditButton() }
            #endif
        }
        .sheet(isPresented: $adding) { AddPlaylistView() }
    }
}

private struct AddPlaylistView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var xtream = false
    @State private var name = ""
    @State private var url = ""
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""

    private var address: String? {
        if xtream { return IPTVPlaylist.xtreamURL(server: server, username: username, password: password) }
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(string: trimmed)?.scheme == nil ? nil : trimmed
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $xtream) {
                    Text("M3U").tag(false)
                    Text("Xtream Codes").tag(true)
                }
                .pickerStyle(.segmented)
                Section {
                    TextField("Name", text: $name)
                    if xtream {
                        TextField("Server", text: $server, prompt: Text("http://example.com:8080"))
                        TextField("Username", text: $username)
                        SecureField("Password", text: $password)
                    } else {
                        TextField("Playlist Address", text: $url, prompt: Text("https://…/playlist.m3u"))
                    }
                }
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            }
            .formStyle(.grouped)
            .navigationTitle("Add Playlist")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        guard let address else { return }
                        let fallback = URL(string: address)?.host() ?? "Playlist"
                        let title = name.trimmingCharacters(in: .whitespaces)
                        model.preferences.iptvPlaylists.append(IPTVPlaylist(name: title.isEmpty ? fallback : title, url: address))
                        dismiss()
                    }
                    .disabled(address == nil)
                }
            }
        }
    }
}
