import SwiftUI
import NextupKit

/// Every service Nextup signs in to, split by what it does. Each row opens that service's page.
struct ConnectionsSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync

    var body: some View {
        @Bindable var model = model
        let _ = model.accountsRevision
        Form {
            Section {
                ForEach(DebridService.allCases) { service in
                    ServiceLink(title: service.displayName, connected: !model.secret(service.secretKey).isEmpty) {
                        DebridAccountRow(service: service)
                    }
                }
                if model.configuredDebrid.count > 1 {
                    Picker("Play Torrents With", selection: $model.preferredDebrid) {
                        Text("Automatic").tag(DebridService?.none)
                        ForEach(model.configuredDebrid) { Text($0.displayName).tag(DebridService?.some($0)) }
                    }
                }
            } header: {
                Text("Debrid")
            } footer: {
                Text("Turns torrent sources into streams you can play and download.")
            }

            Section {
                ServiceLink(title: "Trakt", connected: model.trakt.isSignedIn) { TraktSection() }
                ServiceLink(title: "Simkl", connected: model.simkl.isSignedIn) { SimklSection() }
                ServiceLink(title: "MDBList", connected: model.mdblist.isConfigured) { MDBListSection() }
            } header: {
                Text("Trackers")
            } footer: {
                Text("Keep your history and watchlists in sync, and add their lists to Home.")
            }

            Section {
                ServiceLink(title: "TMDB", connected: model.hasTMDB) { MetadataSection() }
                ServiceLink(title: "OMDb", connected: model.omdb.isConfigured) { OMDbSection() }
            } header: {
                Text("Metadata")
            } footer: {
                Text("Artwork, details and scores on title pages.")
            }

            Section {
                NavigationLink {
                    SyncSettingsView()
                } label: {
                    LabeledContent("Sync", value: sync.isConnected ? sync.account.preset.displayName : "Off")
                }
            } footer: {
                Text("Keeps addons, accounts and what you watch the same on all your Apple devices.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Connections")
    }
}

/// A row that opens one service's page, saying whether it is connected.
private struct ServiceLink<Page: View>: View {
    let title: String
    let connected: Bool
    @ViewBuilder let page: () -> Page

    var body: some View {
        NavigationLink {
            Form { page() }.formStyle(.grouped).navigationTitle(title)
        } label: {
            LabeledContent(title, value: connected ? "Connected" : "Not set")
        }
    }
}

// MARK: Debrid

struct DebridAccountRow: View {
    @Environment(AppModel.self) private var model
    let service: DebridService
    @State private var key = ""
    @State private var status: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(service.displayName).font(.headline)
                Spacer()
                Link("Get API key", destination: service.apiKeyPageURL).font(.footnote)
            }
            SecureField("API key", text: $key)
                .textContentType(.password)
                .autocorrectionDisabled()
            HStack {
                Button(checking ? "Checking…" : "Save & Verify") { Task { await verify() } }
                    .disabled(key.isEmpty || checking)
                if !model.secret(service.secretKey).isEmpty {
                    Button("Remove", role: .destructive) {
                        key = ""
                        status = nil
                        model.setSecret(nil, for: service.secretKey)
                    }
                }
                Spacer()
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
        .padding(.vertical, 4)
        .onAppear { key = model.secret(service.secretKey) }
    }

    private func verify() async {
        checking = true
        defer { checking = false }
        model.setSecret(key, for: service.secretKey)
        guard let provider = DebridFactory.provider(service, secrets: model.secrets) else { return }
        do {
            let account = try await provider.account()
            var text = account.username + (account.isPremium ? " · Premium" : " · Not premium")
            if let until = account.premiumUntil { text += " until \(until.formatted(date: .abbreviated, time: .omitted))" }
            status = text
        } catch {
            status = error.localizedDescription
        }
    }
}

// MARK: Metadata

struct MetadataSection: View {
    @Environment(AppModel.self) private var model
    @State private var token = ""

    var body: some View {
        Section {
            SecureField("TMDB read access token", text: $token)
                .textContentType(.password)
                .autocorrectionDisabled()
            HStack {
                Button("Save") { model.setSecret(token, for: SecretKey.tmdbToken) }
                    .disabled(token == model.secret(SecretKey.tmdbToken))
                Spacer()
                Link("Get a token", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
            }
        } footer: {
            Text(model.hasTMDB ? "Connected. Home, search and title pages use TMDB."
                               : "Powers Home, search and title pages. Without it, Nextup uses your catalog addons.")
        }
        .onAppear { token = model.secret(SecretKey.tmdbToken) }
    }
}

// MARK: API keys

struct OMDbSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        APIKeySection(
            secretKey: SecretKey.omdbKey, isConfigured: model.omdb.isConfigured,
            linkTitle: "Get a free key", link: URL(string: "https://www.omdbapi.com/apikey.aspx")!,
            footer: "Adds IMDb, Rotten Tomatoes and Metacritic scores. The free key allows 1,000 titles a day; scores are saved, so each title is asked for once."
        ) { status in
            guard model.omdb.isConfigured else { status.wrappedValue = nil; return }
            status.wrappedValue = "Checking…"
            do {
                let found = try await model.omdb.ratings(imdbID: "tt0111161", cacheFor: 0)
                status.wrappedValue = found.isEmpty ? "OMDb answered, but without scores." : "Connected."
            } catch {
                status.wrappedValue = "OMDb didn't accept this key: \(error.localizedDescription)"
            }
        }
    }
}

struct MDBListSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        APIKeySection(
            secretKey: SecretKey.mdblistKey, isConfigured: model.mdblist.isConfigured,
            linkTitle: "Get an API key", link: URL(string: "https://mdblist.com/preferences/")!,
            footer: "Scrobbles what you watch, adds your watchlist and lists to Home and Discover, and supplies ratings."
        ) { status in
            status.wrappedValue = "Checking…"
            do {
                let account = try await model.mdblist.account()
                status.wrappedValue = "Connected" + (account.username.map { " as \($0)" } ?? "") + "."
                await model.refreshMDBListLists()
            } catch {
                status.wrappedValue = "MDBList didn't accept this key: \(error.localizedDescription)"
            }
        }
    }
}

/// A service that needs only an API key: the field, Save (which checks the key), where to get
/// one, and Remove. The footer shows the check's result in place of the description.
private struct APIKeySection: View {
    @Environment(AppModel.self) private var model
    let secretKey: String
    let isConfigured: Bool
    let linkTitle: LocalizedStringKey
    let link: URL
    let footer: String
    /// Runs after the key is saved, writing its progress and result into the status line.
    let verify: @MainActor (_ status: Binding<String?>) async -> Void
    @State private var key = ""
    @State private var status: String?

    var body: some View {
        Section {
            SecureField("API Key", text: $key)
                .autocorrectionDisabled()
                .onSubmit(save)
            Button("Save") { save() }.disabled(key.trimmingCharacters(in: .whitespaces) == model.secret(secretKey))
            Link(linkTitle, destination: link)
            if isConfigured {
                Button("Remove Key", role: .destructive) {
                    model.setSecret(nil, for: secretKey)
                    key = ""
                    status = nil
                }
            }
        } footer: {
            Text(status ?? footer)
        }
        .onAppear { key = model.secret(secretKey) }
    }

    private func save() {
        model.setSecret(key, for: secretKey)
        Task { await verify($status) }
    }
}
