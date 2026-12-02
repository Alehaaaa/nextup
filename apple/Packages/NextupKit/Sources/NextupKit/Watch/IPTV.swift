import Foundation

/// A saved IPTV playlist: an M3U address, or an Xtream Codes login turned into one.
public struct IPTVPlaylist: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var url: String

    public init(id: UUID = UUID(), name: String, url: String) {
        self.id = id
        self.name = name
        self.url = url
    }

    /// The M3U address an Xtream Codes server serves for a login.
    public static func xtreamURL(server: String, username: String, password: String) -> String? {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !username.isEmpty else { return nil }
        if !base.lowercased().hasPrefix("http") { base = "http://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value }
        return "\(base)/get.php?username=\(encode(username))&password=\(encode(password))&type=m3u_plus&output=ts"
    }
}

public struct IPTVChannel: Identifiable, Hashable, Sendable {
    public var name: String
    public var url: URL
    public var group: String
    public var logo: URL?
    public var tvgID: String?

    public var id: String { url.absoluteString + "|" + name }
}

public enum M3UParser {
    public static func parse(_ text: String) -> [IPTVChannel] {
        var channels: [IPTVChannel] = []
        var pending: (name: String, group: String?, logo: URL?, tvgID: String?)?
        var extGroup: String?
        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return }
            if line.hasPrefix("#EXTINF") {
                let attributes = Self.attributes(line)
                let name = Self.title(line)
                pending = (name.isEmpty ? (attributes["tvg-name"] ?? "Channel") : name,
                           attributes["group-title"].flatMap { $0.isEmpty ? nil : $0 },
                           attributes["tvg-logo"].flatMap { URL(string: $0) },
                           attributes["tvg-id"].flatMap { $0.isEmpty ? nil : $0 })
                extGroup = nil
            } else if line.hasPrefix("#EXTGRP:") {
                extGroup = String(line.dropFirst("#EXTGRP:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#") {
                return
            } else if let info = pending, let url = URL(string: line), url.scheme != nil {
                channels.append(IPTVChannel(name: info.name.cleanedText, url: url, group: (info.group ?? extGroup ?? "Other").cleanedText,
                                            logo: info.logo, tvgID: info.tvgID))
                pending = nil
                extGroup = nil
            }
        }
        return channels
    }

    /// key="value" pairs on an #EXTINF line.
    static func attributes(_ line: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(pattern: #"([A-Za-z0-9_-]+)="([^"]*)""#) else { return [:] }
        var result: [String: String] = [:]
        let header = headerPart(line)
        for match in regex.matches(in: header, range: NSRange(header.startIndex..., in: header)) {
            guard let key = Range(match.range(at: 1), in: header), let value = Range(match.range(at: 2), in: header) else { continue }
            result[header[key].lowercased()] = String(header[value])
        }
        return result
    }

    /// The display name after the comma that is outside quotes.
    static func title(_ line: String) -> String {
        let header = headerPart(line)
        return String(line.dropFirst(header.count + 1)).trimmingCharacters(in: .whitespaces)
    }

    /// Everything before the first comma outside quotes.
    private static func headerPart(_ line: String) -> String {
        var inQuotes = false
        for (offset, character) in line.enumerated() {
            if character == "\"" { inQuotes.toggle() }
            if character == ",", !inQuotes { return String(line.prefix(offset)) }
        }
        return line
    }
}

/// TV-style "now playing" for a channel of titles: the same title for everyone for a slot of
/// time, then the next, like the Flutter app's Stremio TV.
public enum ChannelSchedule {
    /// Index of the title on air at `date` in a channel of `count` titles.
    public static func index(channelID: String, count: Int, date: Date, slotMinutes: Int = 90) -> Int {
        guard count > 0 else { return 0 }
        let slot = Int(date.timeIntervalSince1970) / max(60, slotMinutes * 60)
        return Int((stableHash("\(channelID)#\(slot)")) % UInt64(count))
    }

    /// When the current slot ends.
    public static func slotEnd(date: Date, slotMinutes: Int = 90) -> Date {
        let length = Double(max(60, slotMinutes * 60))
        return Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / length) + 1) * length)
    }

    /// FNV-1a: the same on every device and launch (Swift's Hasher is seeded per process).
    static func stableHash(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

/// A Nextup TV channel: keywords searched across torrent providers, playing a random result.
public struct KeywordChannel: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var keywords: [String]

    public init(id: UUID = UUID(), name: String, keywords: [String]) {
        self.id = id
        self.name = name
        self.keywords = keywords
    }

    /// "a, b; c" → ["a", "b", "c"].
    public static func keywords(from text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
