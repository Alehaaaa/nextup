import Combine
import SwiftUI
import NextupKit

#if os(iOS)
import UIKit

/// Lets background downloads finish while the app is suspended or closed.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var pendingBackgroundCompletion: (() -> Void)?

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == DownloadManager.sessionIdentifier else { completionHandler(); return }
        Self.pendingBackgroundCompletion = completionHandler
        NotificationCenter.default.post(name: .nextupBackgroundSessionEvents, object: nil)
    }
}

extension Notification.Name {
    static let nextupBackgroundSessionEvents = Notification.Name("nextup.backgroundSessionEvents")
}
#endif

@main
struct NextupApp: App {
    @State private var model: AppModel
    @State private var sync: SyncController
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    init() {
        // Artwork is fetched by AsyncImage through the shared session: a larger cache stops posters
        // reloading (and flashing) every time a row scrolls back into view.
        URLCache.shared = URLCache(memoryCapacity: 96 << 20, diskCapacity: 768 << 20)
        Log.start(header: Self.logHeader)
        #if os(iOS)
        CrashReports.shared.start()
        #endif
        let model = AppModel()
        _model = State(initialValue: model)
        _sync = State(initialValue: SyncController(model: model))
        XRayFeature.register(model: model)
    }

    private static var logHeader: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))"
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "version \(version) · \(ProcessInfo.processInfo.operatingSystemVersionString) · \(machine)"
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(sync)
                // Sync when the app opens, comes back, or goes away.
                .task {
                    // Files added to or deleted from the Downloads folder (Files app) since last time.
                    await model.syncDownloadsFolder()
                    await sync.syncNow()
                    // Watched status everywhere comes from the full Trakt history.
                    await model.refreshWatchedHistory()
                    // Shows set to keep their next episodes: queue whatever became due elsewhere.
                    await model.topUpAllAutoDownloads()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .inactive { Task { await sync.syncNow() } }
                    if phase == .active { Task { await model.refreshWatchedHistory() } }
                    if phase == .active { Task { await model.syncDownloadsFolder() } }
                    #if os(iOS)
                    if phase == .active { Task { await model.updates.checkAutomatically() } }
                    #endif
                }
                #if os(iOS)
                .task { await model.updates.checkAutomatically() }
                .onReceive(NotificationCenter.default.publisher(for: .nextupBackgroundSessionEvents)) { _ in
                    model.downloads.backgroundCompletion = AppDelegate.pendingBackgroundCompletion
                    AppDelegate.pendingBackgroundCompletion = nil
                }
                .task {
                    // Relaunched by the system for download events before any UI existed.
                    if let pending = AppDelegate.pendingBackgroundCompletion {
                        model.downloads.backgroundCompletion = pending
                        AppDelegate.pendingBackgroundCompletion = nil
                    }
                }
                #endif
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        #if os(macOS)
        .defaultSize(width: 1280, height: 800)
        .commands { NextupCommands() }
        #endif

        #if os(macOS)
        // Each stream opens in its own window on the Mac, like a native player.
        WindowGroup("Player", for: PlaybackRequest.self) { $request in
            if let request {
                PlayerView(request: request)
                    .environment(model)
                    .preferredColorScheme(.dark)
            }
        }
        .defaultSize(width: 1280, height: 720)

        Settings {
            NavigationStack { SettingsView() }
                .environment(model)
                .environment(sync)
                .frame(minWidth: 560, minHeight: 520)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
        #endif
    }
}

#if os(macOS)
struct NextupCommands: Commands {
    @FocusedValue(\.sectionSelection) private var selection

    var body: some Commands {
        CommandMenu("Go") {
            ForEach(Array(AppSection.allCases.filter { $0 != .settings }.enumerated()), id: \.element) { index, section in
                Button(section.title) { selection?.wrappedValue = section }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
    }
}

struct SectionSelectionKey: FocusedValueKey {
    typealias Value = Binding<AppSection>
}

extension FocusedValues {
    var sectionSelection: Binding<AppSection>? {
        get { self[SectionSelectionKey.self] }
        set { self[SectionSelectionKey.self] = newValue }
    }
}
#endif
