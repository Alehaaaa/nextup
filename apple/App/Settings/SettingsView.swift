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
