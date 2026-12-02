import Foundation

/// A torrent (or magnet) sitting in a debrid account, as the Cloud page lists it.
public struct CloudItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var bytes: Int64
    public var added: Date?
    /// 0...1.
    public var progress: Double
    public var isReady: Bool
    public var status: String
    /// Filled when the list call already returns the files (TorBox).
    public var files: [CloudFile]?

    public init(id: String, name: String, bytes: Int64, added: Date?, progress: Double, isReady: Bool, status: String, files: [CloudFile]? = nil) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.added = added
        self.progress = progress
        self.isReady = isReady
        self.status = status
        self.files = files
    }
}

/// A file inside a cloud item. `link` is whatever the provider needs to unlock it.
public struct CloudFile: Identifiable, Hashable, Sendable {
    public var id: String
    public var path: String
    public var bytes: Int64
    public var link: String?

    public init(id: String, path: String, bytes: Int64, link: String? = nil) {
        self.id = id
        self.path = path
        self.bytes = bytes
        self.link = link
    }

    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    public var isVideo: Bool { FilePicker.isVideo(path) }
}

/// Browsing what is already in a debrid account, like the Flutter app's Real-Debrid, TorBox and
/// AllDebrid tabs.
public protocol DebridCloud: DebridProvider {
    func cloudItems() async throws -> [CloudItem]
    func cloudFiles(of item: CloudItem) async throws -> [CloudFile]
    func cloudLink(for file: CloudFile, in item: CloudItem) async throws -> ResolvedStream
    func deleteCloudItem(_ item: CloudItem) async throws
}

extension DebridFactory {
    public static func cloud(_ service: DebridService, secrets: SecretStoring) -> DebridCloud? {
        provider(service, secrets: secrets) as? DebridCloud
    }
}

/// Reads a release name ("Show.Name.S02E05.1080p.WEB-DL.mkv") well enough to label and match it.
public struct ReleaseName: Hashable, Sendable {
    public var title: String
    public var year: Int?
    public var season: Int?
    public var episode: Int?

    public init(_ raw: String) {
        var name = raw.split(separator: "/").last.map(String.init) ?? raw
        if FilePicker.isVideo(name) || name.lowercased().hasSuffix(".srt") { name = (name as NSString).deletingPathExtension }
        name = name.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression)
        let spaced = name.replacingOccurrences(of: #"[._]+"#, with: " ", options: .regularExpression)
        let range = NSRange(spaced.startIndex..., in: spaced)

        var cut = spaced.endIndex
        func capture(_ pattern: String) -> NSTextCheckingResult? {
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))?.firstMatch(in: spaced, range: range)
        }
        func int(_ match: NSTextCheckingResult, _ group: Int) -> Int? {
            Range(match.range(at: group), in: spaced).flatMap { Int(spaced[$0]) }
        }
        func lower(_ match: NSTextCheckingResult) {
            if let r = Range(match.range, in: spaced), r.lowerBound < cut { cut = r.lowerBound }
        }

        if let m = capture(#"\bS(\d{1,2})[ -]?E(\d{1,3})\b"#) ?? capture(#"\b(\d{1,2})x(\d{2,3})\b"#) {
            season = int(m, 1); episode = int(m, 2); lower(m)
        } else if let m = capture(#"\b(?:S|Season )(\d{1,2})\b"#) {
            season = int(m, 1); lower(m)
        }
        // The last year that is not the very start, so "2012.2009" and "Blade Runner 2049 2017" read right.
        let years = (try? NSRegularExpression(pattern: #"[\(\[]?\b((?:19|20)\d{2})\b[\)\]]?"#))?.matches(in: spaced, range: range) ?? []
        if let m = years.last(where: { $0.range.location > 0 }) {
            year = int(m, 1); lower(m)
        }
        if let m = capture(#"\b(2160p|1080p|720p|480p|4K|UHD|WEB[ -]?DL|WEBRip|BluRay|BDRip|HDTV|DVDRip|REMUX|x26[45]|HEVC|HDR)\b"#) { lower(m) }

        let trimmed = spaced[..<cut].trimmingCharacters(in: CharacterSet(charactersIn: " -([")).trimmingCharacters(in: .whitespaces)
        title = trimmed.isEmpty ? spaced.trimmingCharacters(in: .whitespaces) : trimmed
    }
}
