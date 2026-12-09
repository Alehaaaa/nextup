import SwiftUI
import NextupKit

/// A short page of rows, each opening its own small page: every outside service sits behind
/// Connections, then how the app behaves, then content and storage. The same view on iPhone, iPad and Mac.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync

    var body: some View {
        let _ = model.accountsRevision
        Form {
            Section {
                NavigationLink {
                    ConnectionsSettingsView()
                } label: {
                    LabeledContent("Connections", value: connectionsSummary)
                }
            } footer: {
                Text("Debrid, trackers, metadata and sync.")
            }

            Section {
                NavigationLink {
                    PlaybackSettingsView()
                } label: {
                    Text("Playback")
                }
                NavigationLink {
                    SourceSettingsView()
                } label: {
                    LabeledContent("Sources & Filters", value: sourcesSummary)
                }
                NavigationLink {
                    DownloadSettingsView()
                } label: {
                    LabeledContent("Downloads", value: model.preferences.seriesDownload.title)
                }
                NavigationLink {
                    HomeSettingsView()
                } label: {
                    Text("Home")
                }
                NavigationLink {
                    RatingsSettingsView()
                } label: {
                    LabeledContent("Ratings", value: ratingsSummary)
                }
            } header: {
                Text("App")
            }

            Section {
                NavigationLink {
                    Form { AddonsSection() }.formStyle(.grouped).navigationTitle("Addons")
                } label: {
                    LabeledContent("Addons", value: "\(model.addons.filter(\.enabled).count) on")
                }
                NavigationLink {
                    ProvidersSettingsView()
                } label: {
                    let _ = model.providersRevision
                    LabeledContent("Providers", value: "\(model.providers.enabledEngines.count) on")
                }
            } header: {
                Text("Content")
            }

            CacheSection()
            AboutSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }

    private var connectionsSummary: String {
        let connected = [
            !model.configuredDebrid.isEmpty,
            model.trakt.isSignedIn,
            model.simkl.isSignedIn,
            model.mdblist.isConfigured,
            model.hasTMDB,
            model.omdb.isConfigured,
            sync.isConnected,
        ].filter { $0 }.count
        return connected == 0 ? "None" : "\(connected) connected"
    }

    private var ratingsSummary: String {
        guard model.hasRatingProvider else { return "TMDB only" }
        let shown = model.preferences.ratingOrderFull.filter { !model.preferences.hiddenRatings.contains($0) }
        return "\(shown.count) shown"
    }

    private var sourcesSummary: String {
        let count = model.preferences.activeSourceFilterCount
        return count == 0 ? model.preferences.sourceSort.title : (count == 1 ? "1 filter" : "\(count) filters")
    }
}

// MARK: Connections

/// Every service Nextup signs in to, split by what it does. Each row opens that service's page.
private struct ConnectionsSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync

    var body: some View {
        @Bindable var model = model
        let _ = model.accountsRevision
        Form {
            Section {
                ForEach(DebridService.allCases) { service in
                    NavigationLink {
                        Form { DebridAccountRow(service: service) }.formStyle(.grouped).navigationTitle(service.displayName)
                    } label: {
                        LabeledContent(service.displayName, value: model.secret(service.secretKey).isEmpty ? "Not set" : "Connected")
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
                NavigationLink {
                    Form { TraktSection() }.formStyle(.grouped).navigationTitle("Trakt")
                } label: {
                    LabeledContent("Trakt", value: model.trakt.isSignedIn ? "Connected" : "Not set")
                }
                NavigationLink {
                    Form { SimklSection() }.formStyle(.grouped).navigationTitle("Simkl")
                } label: {
                    LabeledContent("Simkl", value: model.simkl.isSignedIn ? "Connected" : "Not set")
                }
                NavigationLink {
                    Form { MDBListSection() }.formStyle(.grouped).navigationTitle("MDBList")
                } label: {
                    LabeledContent("MDBList", value: model.mdblist.isConfigured ? "Connected" : "Not set")
                }
            } header: {
                Text("Trackers")
            } footer: {
                Text("Keep your history and watchlists in sync, and add their lists to Home.")
            }

            Section {
                NavigationLink {
                    Form { MetadataSection() }.formStyle(.grouped).navigationTitle("TMDB")
                } label: {
                    LabeledContent("TMDB", value: model.hasTMDB ? "Connected" : "Not set")
                }
                NavigationLink {
                    Form { OMDbSection() }.formStyle(.grouped).navigationTitle("OMDb")
                } label: {
                    LabeledContent("OMDb", value: model.omdb.isConfigured ? "Connected" : "Not set")
                }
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

// MARK: Cache

private struct CacheSection: View {
    @Environment(AppModel.self) private var model
    @State private var size: Int64?
    @State private var clearing = false

    var body: some View {
        Section {
            LabeledContent("Saved Answers and Artwork", value: size.map { Format.bytes($0) ?? "None" } ?? "…")
            Button(clearing ? "Clearing…" : "Clear Cache", role: .destructive) {
                clearing = true
                Task {
                    await model.clearCaches()
                    size = await model.cacheSize()
                    clearing = false
                }
            }
            .disabled(clearing)
        } header: {
            Text("Storage")
        } footer: {
            Text("Titles, lists and ratings are kept for hours to days so pages open instantly and work offline. Downloads are not affected.")
        }
        .task { size = await model.cacheSize() }
    }
}

// MARK: OMDb

private struct OMDbSection: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var status: String?

    var body: some View {
        Section {
            SecureField("API Key", text: $key)
                .autocorrectionDisabled()
                .onSubmit(save)
            Button("Save") { save() }.disabled(key.trimmingCharacters(in: .whitespaces) == model.secret(SecretKey.omdbKey))
            Link("Get a free key", destination: URL(string: "https://www.omdbapi.com/apikey.aspx")!)
            if model.omdb.isConfigured {
                Button("Remove Key", role: .destructive) {
                    model.setSecret(nil, for: SecretKey.omdbKey)
                    key = ""
                    status = nil
                }
            }
        } footer: {
            Text(status ?? "Adds IMDb, Rotten Tomatoes and Metacritic scores. The free key allows 1,000 titles a day; scores are saved, so each title is asked for once.")
        }
        .onAppear { key = model.secret(SecretKey.omdbKey) }
    }

    private func save() {
        model.setSecret(key, for: SecretKey.omdbKey)
        guard model.omdb.isConfigured else { status = nil; return }
        status = "Checking…"
        Task {
            do {
                let found = try await model.omdb.ratings(imdbID: "tt0111161", cacheFor: 0)
                status = found.isEmpty ? "OMDb answered, but without scores." : "Connected."
            } catch {
                status = "OMDb didn't accept this key: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: Ratings

private struct RatingsSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            if !model.hasRatingProvider {
                Section {
                    Label("Add an OMDb or MDBList key to see more than TMDB's score.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(model.preferences.ratingOrderFull) { source in
                    Toggle(isOn: Binding(
                        get: { !model.preferences.hiddenRatings.contains(source) },
                        set: { on in
                            if on { model.preferences.hiddenRatings.remove(source) } else { model.preferences.hiddenRatings.insert(source) }
                        }
                    )) {
                        HStack(spacing: 12) {
                            RatingIcon(source: source, size: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.title)
                                Text(source.providers).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onMove { from, to in
                    var order = model.preferences.ratingOrderFull
                    order.move(fromOffsets: from, toOffset: to)
                    model.preferences.ratingOrder = order
                }
            } header: {
                Text("Shown on Title Pages")
            } footer: {
                Text("Drag to set the order. MDBList supplies every score; OMDb covers IMDb, Rotten Tomatoes critics and Metacritic.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Ratings")
        #if os(iOS)
        .toolbar { EditButton() }
        #endif
    }
}

// MARK: Metadata

private struct MetadataSection: View {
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

// MARK: Debrid

private struct DebridAccountRow: View {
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

// MARK: Trakt

private struct TraktSection: View {
    @Environment(AppModel.self) private var model
    @State private var showingSignIn = false
    @State private var signedIn = false

    var body: some View {
        Section {
            if signedIn {
                Label("Connected to Trakt", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Sign out", role: .destructive) {
                    model.trakt.signOut()
                    model.accountsChanged()
                    signedIn = false
                }
            } else {
                Button("Connect Trakt") { showingSignIn = true }
            }
        } footer: {
            Text("Scrobbles what you watch and brings your paused items and watchlist to Home and Discover.")
        }
        .onAppear { signedIn = model.trakt.isSignedIn }
        .sheet(isPresented: $showingSignIn, onDismiss: { signedIn = model.trakt.isSignedIn }) {
            TraktSignInView()
                .environment(model)
        }
    }
}

/// Device-code sign-in: works the same on iPhone, iPad and Mac, no web view needed.
private struct TraktSignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var code: TraktDeviceCode?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let code {
                    Text("Go to the address below and enter this code").foregroundStyle(.secondary)
                    Text(code.user_code)
                        .font(.system(size: 44, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                    HStack {
                        Button("Copy Code") { Clipboard.copy(code.user_code) }.buttonStyle(.bordered)
                        if let url = URL(string: code.verification_url) {
                            Button("Open \(url.host ?? "trakt.tv")") { openURL(url) }.buttonStyle(.borderedProminent)
                        }
                    }
                    ProgressView("Waiting for approval…")
                } else {
                    ProgressView()
                }
                if let message { Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .padding(32)
            .navigationTitle("Connect Trakt")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task { await run() }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 360)
        #endif
    }

    private func run() async {
        do {
            let code = try await model.trakt.requestDeviceCode()
            self.code = code
            var interval = UInt64(max(code.interval, 5))
            let deadline = Date().addingTimeInterval(TimeInterval(code.expires_in))
            while Date() < deadline, !Task.isCancelled {
                try await Task.sleep(nanoseconds: interval * 1_000_000_000)
                switch try await model.trakt.poll(deviceCode: code.device_code) {
                case .authorized:
                    model.accountsChanged()
                    dismiss()
                    return
                case .pending: continue
                case .slowDown: interval += 1
                case .expired: message = "The code expired. Close and try again."; return
                case .denied: message = "Access was denied on Trakt."; return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: Simkl and MDBList

private struct SimklSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var pin: SimklClient.PIN?
    @State private var signedIn = false
    @State private var message: String?
    @State private var polling: Task<Void, Never>?

    var body: some View {
        Section {
            if signedIn {
                Label("Connected to Simkl", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("Sign out", role: .destructive) {
                    model.simkl.signOut()
                    model.accountsChanged()
                    signedIn = false
                }
            } else if let pin {
                LabeledContent("Code") {
                    Text(pin.user_code).font(.title2.monospaced().weight(.bold)).textSelection(.enabled)
                }
                Button("Copy Code") { Clipboard.copy(pin.user_code) }
                Button("Open simkl.com/pin") { openURL(URL(string: pin.verification_url ?? "https://simkl.com/pin")!) }
                HStack { ProgressView(); Text("Waiting for approval…").foregroundStyle(.secondary) }
            } else {
                Button("Connect Simkl") { start() }
            }
        } footer: {
            Text(message ?? "Scrobbles what you watch and adds your Simkl lists to Home and Discover.")
        }
        .onAppear { signedIn = model.simkl.isSignedIn }
        .onDisappear { polling?.cancel() }
    }

    private func start() {
        message = nil
        polling?.cancel()
        polling = Task {
            do {
                let pin = try await model.simkl.requestPIN()
                self.pin = pin
                let interval = UInt64(max(pin.interval ?? 5, 3))
                let deadline = Date().addingTimeInterval(TimeInterval(pin.expires_in ?? 900))
                while Date() < deadline, !Task.isCancelled {
                    try await Task.sleep(nanoseconds: interval * 1_000_000_000)
                    if (try? await model.simkl.poll(code: pin.user_code)) == true {
                        signedIn = true
                        self.pin = nil
                        model.accountsChanged()
                        return
                    }
                }
                self.pin = nil
                if !Task.isCancelled { message = "The code expired. Try again." }
            } catch is CancellationError {
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

private struct MDBListSection: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var status: String?

    var body: some View {
        Section {
            SecureField("API Key", text: $key)
                .autocorrectionDisabled()
                .onSubmit(save)
            Button("Save") { save() }.disabled(key.trimmingCharacters(in: .whitespaces) == model.secret(SecretKey.mdblistKey))
            Link("Get an API key", destination: URL(string: "https://mdblist.com/preferences/")!)
            if model.mdblist.isConfigured {
                Button("Remove Key", role: .destructive) {
                    model.setSecret(nil, for: SecretKey.mdblistKey)
                    key = ""
                    status = nil
                }
            }
        } footer: {
            Text(status ?? "Scrobbles what you watch, adds your watchlist and lists to Home and Discover, and supplies ratings.")
        }
        .onAppear { key = model.secret(SecretKey.mdblistKey) }
    }

    private func save() {
        model.setSecret(key, for: SecretKey.mdblistKey)
        status = "Checking…"
        Task {
            do {
                let account = try await model.mdblist.account()
                status = "Connected" + (account.username.map { " as \($0)" } ?? "") + "."
                await model.refreshMDBListLists()
            } catch {
                status = "MDBList didn't accept this key: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: Addons

private struct AddonsSection: View {
    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var installing = false
    @State private var message: String?

    var body: some View {
        @Bindable var model = model
        Section {
            ForEach($model.addons) { $addon in
                Toggle(isOn: $addon.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(addon.manifest.name)
                        Text(capabilities(addon)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { model.removeAddons(at: $0) }
            .onMove { model.moveAddons(from: $0, to: $1) }

            HStack {
                TextField("Addon URL (https:// or stremio://)", text: $url)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                Button(installing ? "Installing…" : "Install") { Task { await install(url) } }
                    .disabled(url.isEmpty || installing)
            }
            if !model.addons.contains(where: { $0.manifest.id == "com.linvo.cinemeta" }) {
                Button("Install Cinemeta (catalogs and metadata)") {
                    Task { await install("https://v3-cinemeta.strem.io/manifest.json") }
                }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Addons")
        } footer: {
            Text("Addons are asked for streams in this order. Swipe to remove, drag to reorder.")
        }
    }

    private func capabilities(_ addon: InstalledAddon) -> String {
        let names = addon.manifest.resources.map(\.name)
        return (["v" + addon.manifest.version] + names).joined(separator: " · ")
    }

    private func install(_ raw: String) async {
        installing = true
        defer { installing = false }
        do {
            try await model.install(addonURL: raw)
            url = ""
            message = "Installed."
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: About

private struct AboutSection: View {
    var body: some View {
        Section {
            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
            #if os(iOS)
            UpdateRows()
            #endif
            Link("Source Code", destination: URL(string: "https://github.com/Alehaaaa/nextup")!)
            if let log = Log.currentFile {
                ShareLink("Share Log", item: log)
            }
        } header: {
            Text("About")
        } footer: {
            Text("An unofficial fork of Debrify, not affiliated with the Debrify project.")
        }
    }
}

#if os(iOS)
/// Check for Updates, and an Update button when the source has a newer build.
private struct UpdateRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        let updates = model.updates
        if let release = updates.available {
            Button {
                openURL.firstAccepted(updates.installURLs(for: release))
            } label: {
                LabeledContent("Update to \(release.version)") {
                    Image(systemName: "arrow.down.circle.fill")
                }
            }
            if !release.notes.isEmpty {
                Text(release.notes).font(.footnote).foregroundStyle(.secondary)
            }
        }
        Button {
            Task { await updates.check() }
        } label: {
            LabeledContent("Check for Updates") {
                if updates.checking {
                    ProgressView()
                } else {
                    Text(status(updates)).font(.footnote)
                }
            }
        }
        .disabled(updates.checking)
    }

    private func status(_ updates: UpdateChecker) -> String {
        if let error = updates.lastError { return error }
        if updates.available != nil { return "Update available" }
        guard let checked = updates.lastChecked else { return "" }
        return "Up to date · " + checked.formatted(.relative(presentation: .named))
    }
}
#endif

// MARK: Playback

private struct PlaybackSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Play Next Episode Automatically", isOn: $model.preferences.autoplayNextEpisode)
                if model.preferences.autoplayNextEpisode {
                    Stepper("Up Next Countdown: \(model.preferences.upNextCountdown) s",
                            value: $model.preferences.upNextCountdown, in: 3...30)
                }
                Toggle("Show Skip Intro", isOn: $model.preferences.showSkipIntro)
                Toggle("Skip Intros Automatically", isOn: $model.preferences.autoSkipIntro)
                Toggle("Show X-Ray", isOn: $model.preferences.showXRay)
                Picker("Subtitles", selection: $model.preferences.subtitleLanguage) {
                    Text("Off").tag("")
                    ForEach(["eng", "spa", "fre", "ger", "ita", "por", "pob", "dut", "rus", "jpn", "kor", "chi", "ara", "tur", "pol"], id: \.self) {
                        Text(SubtitleTrack.languageName($0) + ($0 == "pob" ? " (Brazil)" : "")).tag($0)
                    }
                }
                if model.preferences.showXRay {
                    NavigationLink("Amazon X-Ray") { AmazonXRaySettingsView() }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text("Subtitles turn on in this language when available; the captions button in the player changes them. X-Ray shows who is on screen when the controls are up.")
            }

            Section {
                Toggle("Hide Spoilers", isOn: $model.preferences.hideSpoilers)
            } footer: {
                Text("Blurs the stills, titles and descriptions of episodes you haven't watched yet, on title pages and in Downloads.")
            }

        }
        .formStyle(.grouped)
        .navigationTitle("Playback")
    }
}

// MARK: Downloads

private struct DownloadSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("For Shows", selection: $model.preferences.seriesDownload) {
                    ForEach(SeriesDownload.allCases) { Text($0.title).tag($0) }
                }
                if model.preferences.seriesDownload == .next {
                    Stepper("Next \(model.preferences.nextEpisodeCount) Episodes",
                            value: $model.preferences.nextEpisodeCount, in: 2...20)
                }
            } footer: {
                Text("Several episodes always use the best source for each. What a single Download does is set in Sources & Filters.")
            }

            Section {
                Picker("Highest Quality", selection: $model.preferences.downloadMaxQuality) {
                    Text("No Limit").tag(0)
                    ForEach([StreamQuality.uhd2160, .hd1080, .hd720, .sd], id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                #if os(iOS)
                Toggle("Download Over Cellular", isOn: $model.preferences.downloadOverCellular)
                #endif
            } footer: {
                Text("Applies when Nextup picks the source. Sources you choose yourself download as they are.")
            }

            Section {
                LabeledContent("Used by Downloads", value: Format.bytes(model.downloads.usedBytes) ?? "None")
                if let free = DownloadManager.availableBytes, let text = Format.bytes(free) {
                    LabeledContent("Available", value: text)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Downloads")
    }
}

// MARK: Home

private struct HomeSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Featured Carousel", isOn: $model.preferences.showHero)
                Toggle("Landscape Artwork", isOn: $model.preferences.landscapeCards)
                Toggle("Hide Titles and Ratings", isOn: $model.preferences.hideCardTitles)
                Toggle("One Continue Watching Row", isOn: $model.preferences.mergeContinueWatching)
            }
            Section {
                NavigationLink("Home Rows") { HomeRowsSettingsList() }
                NavigationLink("Collections") { CollectionsSettingsView() }
            } footer: {
                Text("Choose which rows Home shows and drag them into order. Edit Home at the bottom of Home does the same.")
            }
            Section {
                NavigationLink { QuickAccessSettingsView() } label: {
                    LabeledContent("Quick Access", value: quickAccessSummary)
                }
            } footer: {
                Text("Shortcuts next to Settings at the top right of Home, such as Clips. Pin as many as you like.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Home")
    }

    private var quickAccessSummary: String {
        let pinned = model.preferences.quickAccess
        switch pinned.count {
        case 0: return "None"
        case 1: return pinned[0].title
        default: return "\(pinned.count) pinned"
        }
    }
}

/// Edit Home's row list, pushed inside Settings instead of shown as a sheet.
private struct HomeRowsSettingsList: View {
    var body: some View {
        HomeEditorView()
    }
}
