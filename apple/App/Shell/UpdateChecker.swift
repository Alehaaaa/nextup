import Foundation
import Observation
import NextupKit

/// Looks for a newer build in the "Nextup Swift" SideStore source, the same apps.json SideStore and
/// AltStore read. Checks on launch (at most every few hours) and from Settings → About.
@MainActor
@Observable
final class UpdateChecker {
    struct Release: Equatable, Identifiable {
        let version: String
        let notes: String
        let date: Date?
        let downloadURL: URL
        var id: String { version }
    }

    static let sourceURL = URL(string: "https://raw.githubusercontent.com/Alehaaaa/nextup/sidestore-native/apps.json")!
    static let bundleID = "com.alehaaaa.nextup.native"

    /// The newest build when it is newer than this one.
    private(set) var available: Release?
    private(set) var checking = false
    private(set) var lastError: String?
    private(set) var lastChecked: Date?
    /// Set by an automatic check that found a version the user hasn't dismissed; Root shows the alert.
    var prompt: Release?

    private let defaults = UserDefaults.standard
    private enum Keys {
        static let lastCheck = "nextup.update.lastCheck"
        static let skipped = "nextup.update.skippedVersion"
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Builds from Xcode keep the project's 0.1.0; only CI builds have a real version to compare.
    var isReleaseBuild: Bool { currentVersion != "0.1.0" }

    init() {
        let last = defaults.double(forKey: Keys.lastCheck)
        lastChecked = last > 0 ? Date(timeIntervalSinceReferenceDate: last) : nil
    }

    /// On launch and when the app comes back: quiet, throttled, and only offers each version once.
    func checkAutomatically() async {
        guard isReleaseBuild, !checking else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 3 * 3600 { return }
        await check()
        if let available, available.version != defaults.string(forKey: Keys.skipped) {
            prompt = available
        }
    }

    /// The Settings button: always asks, and reports what it found.
    func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            var request = URLRequest(url: Self.sourceURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            let (data, _) = try await URLSession.shared.data(for: request)
            let source = try JSONDecoder().decode(Source.self, from: data)
            let versions = source.apps.first { $0.bundleIdentifier == Self.bundleID }?.versions ?? []
            let newest = versions.max { Self.isOlder($0.version, than: $1.version) }
            if let newest, Self.isOlder(currentVersion, than: newest.version), let url = URL(string: newest.downloadURL) {
                available = Release(version: newest.version, notes: Self.cleanNotes(newest.localizedDescription ?? ""),
                                    date: newest.date.flatMap { ISO8601DateFormatter().date(from: $0) }, downloadURL: url)
            } else {
                available = nil
            }
            lastError = nil
            lastChecked = Date()
            defaults.set(lastChecked!.timeIntervalSinceReferenceDate, forKey: Keys.lastCheck)
            Log.info("Update check: running \(currentVersion), newest \(newest?.version ?? "none")", "update")
        } catch {
            lastError = error.localizedDescription
            Log.error("Update check failed: \(error.localizedDescription)", "update")
        }
    }

    /// "Later" on the alert: don't offer this version again on its own; Settings still shows it.
    func skip(_ release: Release) {
        defaults.set(release.version, forKey: Keys.skipped)
        prompt = nil
    }

    /// SideStore first, then AltStore; both take the IPA and re-sign it with the user's certificate.
    func installURLs(for release: Release) -> [URL] {
        let ipa = release.downloadURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return ["sidestore", "altstore"].compactMap { URL(string: "\($0)://install?url=\(ipa)") } + [release.downloadURL]
    }

    /// The alert's text: versions, then the first few lines of what's new.
    static func summary(of release: Release, current: String) -> String {
        var lines = release.notes.components(separatedBy: "\n").filter { !$0.isEmpty }
        if lines.count > 6 { lines = Array(lines.prefix(6)) + ["…"] }
        let head = "Nextup \(release.version) is ready (you have \(current))."
        return lines.isEmpty ? head : head + "\n\n" + lines.joined(separator: "\n")
    }

    // MARK: Parsing

    private struct Source: Decodable {
        let apps: [App]
        struct App: Decodable {
            let bundleIdentifier: String
            let versions: [Version]?
        }
        struct Version: Decodable {
            let version: String
            let date: String?
            let localizedDescription: String?
            let downloadURL: String
        }
    }

    /// Compares dotted versions number by number, so 0.1.100 is newer than 0.1.99.
    static func isOlder(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r }
        }
        return false
    }

    /// The source's changelog ends with build and compare lines; the alert only needs what's new.
    private static func cleanNotes(_ text: String) -> String {
        text.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("Build ") && !$0.hasPrefix("http") && $0 != "What's new:" }
            .map { line in
                // Drop the trailing commit hash, "(18c94485)".
                guard line.hasSuffix(")"), let open = line.lastIndex(of: "("),
                      line[line.index(after: open)..<line.index(before: line.endIndex)].allSatisfy(\.isHexDigit) else { return line }
                return String(line[..<open]).trimmingCharacters(in: .whitespaces)
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
