import SwiftUI
import NextupKit

// MARK: Trakt

struct TraktSection: View {
    @Environment(AppModel.self) private var model
    @State private var showingSignIn = false
    @State private var signedIn = false
    @State private var refreshing = false

    var body: some View {
        Section {
            if signedIn {
                Label("Connected to Trakt", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                LabeledContent("Watched History") {
                    let history = model.watchedHistory.trakt
                    Text("\(history.movies.count) movies · \(history.shows.count) shows")
                }
                Button(refreshing ? "Syncing History…" : "Sync History Now") {
                    refreshing = true
                    Task {
                        await model.refreshWatchedHistory(force: true)
                        refreshing = false
                    }
                }
                .disabled(refreshing)
                Button("Sign out", role: .destructive) {
                    model.trakt.signOut()
                    model.accountsChanged()
                    signedIn = false
                    Task { await model.refreshWatchedHistory() }
                }
            } else {
                Button("Connect Trakt") { showingSignIn = true }
            }
            Toggle("Hide Watched in Discovery", isOn: Binding(get: { model.preferences.hideWatchedInDiscovery },
                                                               set: { model.preferences.hideWatchedInDiscovery = $0 }))
        } footer: {
            Text("Scrobbles what you watch, marks everything in your Trakt history as watched, and brings Continue Watching, recommendations, charts and your lists to Home and Discover. Hide Watched leaves watched titles out of charts and recommendations.")
        }
        .onAppear { signedIn = model.trakt.isSignedIn }
        .sheet(isPresented: $showingSignIn, onDismiss: {
            signedIn = model.trakt.isSignedIn
            if signedIn { Task { await model.refreshWatchedHistory(force: true) } }
        }) {
            TraktSignInView()
                .environment(model)
        }
    }
}

/// Device-code sign-in: works the same on iPhone, iPad and Mac, no web view needed.
struct TraktSignInView: View {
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

// MARK: Simkl

struct SimklSection: View {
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
