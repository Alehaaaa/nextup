import SwiftUI
import NextupKit

/// Kept short on purpose: three groups on one page, each opening its own small page.
/// The same view on iPhone, iPad and in the Mac Settings window.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncController.self) private var sync

    var body: some View {
        @Bindable var model = model
        let _ = model.accountsRevision
        Form {
            Section("Accounts") {
                ForEach(DebridService.allCases) { service in
                    NavigationLink {
                        Form { DebridAccountRow(service: service) }.formStyle(.grouped).navigationTitle(service.displayName)
                    } label: {
                        LabeledContent(service.displayName, value: model.secret(service.secretKey).isEmpty ? "Not set" : "Connected")
                    }
                }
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
                NavigationLink {
                    Form { MetadataSection() }.formStyle(.grouped).navigationTitle("TMDB")
                } label: {
                    LabeledContent("TMDB", value: model.hasTMDB ? "Connected" : "Not set")
                }
                if model.configuredDebrid.count > 1 {
                    Picker("Play torrents with", selection: $model.preferredDebrid) {
                        Text("Automatic").tag(DebridService?.none)
                        ForEach(model.configuredDebrid) { Text($0.displayName).tag(DebridService?.some($0)) }
                    }
                }
            }

            Section {
                NavigationLink {
                    PlaybackSettingsView()
                } label: {
                    LabeledContent("Playback & Sources", value: model.preferences.sourceSort.title)
                }
                NavigationLink {
                    DownloadSettingsView()
                } label: {
                    LabeledContent("Downloads", value: model.preferences.downloadMode == .ask ? "Ask" : "Automatic")
                }
                NavigationLink {
                    HomeSettingsView()
                } label: {
                    Text("Home")
                }
                NavigationLink {
                    ProvidersSettingsView()
                } label: {
                    let _ = model.providersRevision
                    LabeledContent("Providers", value: "\(model.providers.enabledEngines.count) on")
                }
                NavigationLink {
                    Form { AddonsSection() }.formStyle(.grouped).navigationTitle("Addons")
                } label: {
                    LabeledContent("Addons", value: "\(model.addons.filter(\.enabled).count) on")
                }
                NavigationLink {
                    SyncSettingsView()
                } label: {
                    LabeledContent("Sync", value: sync.isConnected ? sync.account.preset.displayName : "Off")
                }
            }

            AboutSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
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
        } header: {
            Text("Metadata")
        } footer: {
            Text(model.hasTMDB ? "TMDB is connected. Home rows, search and title pages use it."
                               : "TMDB powers Home rows, search and title pages. Without it, Nextup uses your catalog addons.")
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
        } header: {
            Text("Trakt")
        } footer: {
            Text("Scrobbles what you watch and shows your paused items and watchlist as Home rows and in Discover.")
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
        } header: {
            Text("Simkl")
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
        } header: {
            Text("MDBList")
        } footer: {
            Text(status ?? "Scrobbles what you watch and adds your MDBList watchlist and lists to Home and Discover.")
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
        Section("About") {
            LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
            Link("Nextup on GitHub", destination: URL(string: "https://github.com/Alehaaaa/nextup")!)
            if let log = Log.currentFile {
                ShareLink(item: log) { Label("Share Today's Log", systemImage: "doc.text") }
            }
            Text("Logs are also in the Files app: On My iPhone → Nextup → Logs.")
                .font(.footnote).foregroundStyle(.secondary)
            Text("Nextup is an unofficial fork of Debrify. It is not affiliated with or endorsed by the Debrify project.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// MARK: Playback & Sources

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
                Text("Subtitles come from OpenSubtitles and any subtitle addon you install; the player's captions button picks another language or file and fixes timing. Intro and credits times come from SkipDB, TheIntroDB and IntroDB. X-Ray shows who is in each scene, from Prime Video's X-Ray for about 3,000 movies, when the player's controls are up; for episodes, pausing shows the episode's cast. Without credits data, Up Next appears 35 seconds before the end.")
            }

            Section {
                Picker("Sort Sources", selection: $model.preferences.sourceSort) {
                    ForEach(SourceSort.allCases) { Text($0.title).tag($0) }
                }
                Picker("Highest Quality", selection: $model.preferences.maxQuality) {
                    Text("No Limit").tag(0)
                    ForEach([StreamQuality.uhd2160, .hd1080, .hd720], id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Cached Sources First", isOn: $model.preferences.cachedFirst)
                Toggle("Hide CAM and Telesync", isOn: $model.preferences.hideLowQualitySources)
            } header: {
                Text("Sources")
            } footer: {
                Text("Also used when Nextup picks a source by itself: Up Next, season downloads and Play Best Source.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Playback & Sources")
    }
}

// MARK: Downloads

private struct DownloadSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("When You Press Download", selection: $model.preferences.downloadMode) {
                    ForEach(DownloadMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("For Shows", selection: $model.preferences.seriesDownload) {
                    ForEach(SeriesDownload.allCases) { Text($0.title).tag($0) }
                }
                if model.preferences.seriesDownload == .next {
                    Stepper("Next \(model.preferences.nextEpisodeCount) Episodes",
                            value: $model.preferences.nextEpisodeCount, in: 2...20)
                }
            } footer: {
                Text("Several episodes always use the best source for each. Long-press an episode to choose its source.")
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
                Text("The quality limit applies when Nextup picks the source, so episodes stay small. Sources you choose yourself are downloaded as they are.")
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
        }
        .formStyle(.grouped)
        .navigationTitle("Home")
    }
}

/// Edit Home's row list, pushed inside Settings instead of shown as a sheet.
private struct HomeRowsSettingsList: View {
    var body: some View {
        HomeEditorView()
    }
}
