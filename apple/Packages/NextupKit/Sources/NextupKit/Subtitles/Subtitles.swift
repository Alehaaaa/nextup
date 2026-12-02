import Foundation

/// One downloadable subtitle file offered by a Stremio subtitles addon (OpenSubtitles and friends).
public struct SubtitleTrack: Hashable, Sendable, Identifiable, Decodable {
    public var id: String
    public var url: URL
    /// ISO 639-2 code as addons send it ("eng", "spa", "pob").
    public var lang: String
    /// Which addon offered it; filled in after decoding.
    public var source: String = ""

    enum CodingKeys: String, CodingKey { case id, url, lang }

    public init(id: String, url: URL, lang: String, source: String = "") {
        self.id = id
        self.url = url
        self.lang = lang
        self.source = source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let url = try c.decode(URL.self, forKey: .url)
        self.url = url
        id = (try? c.decode(String.self, forKey: .id)) ?? url.absoluteString
        lang = (try? c.decode(String.self, forKey: .lang)) ?? "und"
    }

    /// "English", "Spanish", or the raw code when the system doesn't know it.
    public var languageName: String { Self.languageName(lang) }

    public static func languageName(_ code: String) -> String {
        let normalized = Self.aliases[code.lowercased()] ?? code
        return Locale.current.localizedString(forLanguageCode: normalized)?.capitalized(with: .current)
            ?? code.uppercased()
    }

    /// OpenSubtitles' own codes that the system names differently.
    static let aliases: [String: String] = [
        "pob": "pt-BR", "pb": "pt-BR", "fre": "fra", "ger": "deu", "dut": "nld", "chi": "zho",
        "cze": "ces", "gre": "ell", "per": "fas", "rum": "ron", "slo": "slk", "alb": "sqi",
        "arm": "hye", "baq": "eus", "bur": "mya", "geo": "kat", "ice": "isl", "mac": "mkd",
        "mao": "mri", "may": "msa", "wel": "cym", "tib": "bod", "ze": "zho", "zht": "zh-Hant", "zhe": "zho",
    ]

    /// True when `code` (any ISO 639 form) means the same language as `preferred` (ISO 639-2 or 639-1).
    public static func matches(_ code: String, preferred: String) -> Bool {
        guard !preferred.isEmpty else { return false }
        func base(_ c: String) -> String {
            let n = (aliases[c.lowercased()] ?? c).lowercased()
            let language = Locale.Language(identifier: n)
            return language.languageCode?.identifier(.alpha3) ?? n
        }
        if code.lowercased() == preferred.lowercased() { return true }
        if preferred.lowercased() == "pob" { return ["pob", "pb"].contains(code.lowercased()) }
        if ["pob", "pb"].contains(code.lowercased()) { return false }
        return base(code) == base(preferred)
    }
}

/// One timed line of text.
public struct SubtitleCue: Hashable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// SubRip (.srt) and WebVTT (.vtt) to cues. Styling tags are dropped; line breaks are kept.
public enum SubtitleParser {
    public static func parse(_ raw: String) -> [SubtitleCue] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [SubtitleCue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timingIndex].components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = time(parts[0]),
                  let end = time(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { continue }
            let body = lines[(timingIndex + 1)...]
                .map(stripTags)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined(separator: "\n")
            guard !body.isEmpty, end > start else { continue }
            cues.append(SubtitleCue(start: start, end: end, text: body))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// `01:02:03,456`, `01:02:03.456` or `02:03.456`.
    static func time(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let fields = s.split(separator: ":").map(String.init)
        guard (2...3).contains(fields.count), let seconds = Double(fields.last!) else { return nil }
        var total = seconds
        if let minutes = Double(fields[fields.count - 2]) { total += minutes * 60 } else { return nil }
        if fields.count == 3 { guard let hours = Double(fields[0]) else { return nil }; total += hours * 3600 }
        return total
    }

    static func stripTags(_ line: String) -> String {
        var out = line.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)  // ASS-style {\an8}
        return out.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ")
    }

    /// The cue showing at `time`, by binary search over sorted cues.
    public static func cue(at time: Double, in cues: [SubtitleCue]) -> SubtitleCue? {
        var low = 0, high = cues.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        guard let index = found else { return nil }
        // Overlapping cues: show the latest one that still covers the time.
        for i in stride(from: index, through: max(0, index - 3), by: -1) where cues[i].end > time { return cues[i] }
        return nil
    }

    /// Subtitle files come in UTF-8 or a legacy single-byte encoding.
    public static func decode(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        return String(decoding: data, as: UTF8.self)
    }
}

public extension AddonClient {
    /// OpenSubtitles through its free Stremio addon; asked even when it isn't installed.
    static let openSubtitlesBase = "https://opensubtitles-v3.strem.io"

    /// Subtitles from every enabled addon that offers them, plus OpenSubtitles.
    func subtitles(from addons: [InstalledAddon], type: String, id: String) async -> [SubtitleTrack] {
        struct Response: Decodable { let subtitles: [SubtitleTrack]? }
        var bases = addons.filter { $0.enabled && $0.manifest.supports("subtitles", type: type, id: id) }
            .map { ($0.manifest.name, $0.baseURL) }
        // Stremio's public OpenSubtitles v3 addon: no account, no key, no daily limit. Always asked.
        if !bases.contains(where: { $0.1.hasPrefix(Self.openSubtitlesBase) }) { bases.append(("OpenSubtitles", Self.openSubtitlesBase)) }
        var found: [SubtitleTrack] = []
        await withTaskGroup(of: [SubtitleTrack].self) { group in
            for (name, base) in bases {
                group.addTask {
                    guard let url = try? URL.build("\(base)/subtitles/\(type)/\(Self.pathEscape(id)).json"),
                          let response = try? await HTTPClient.shared.json(Response.self, "GET", url) else {
                        Log.error("\(name): no subtitles for \(type) \(id)", "subtitles")
                        return []
                    }
                    return (response.subtitles ?? []).map { var t = $0; t.source = name; return t }
                }
            }
            for await tracks in group { found += tracks }
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.url.absoluteString).inserted }
    }
}
