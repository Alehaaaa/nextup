import Foundation

/// Turning bytes from the outside world into readable text: subtitles, playlists, provider pages
/// and addon answers come in UTF-8, UTF-16 or legacy Windows/Latin encodings, and names are often
/// double-encoded ("CafÃ©") or carry HTML entities ("Tom &amp; Jerry").
public enum TextDecoding {
    /// Decodes with a byte-order mark first, then UTF-8, then Windows-1252, then Latin-1.
    public static func string(from data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let text = String(data: data.dropFirst(3), encoding: .utf8) { return text }
        if data.starts(with: [0xFF, 0xFE]), let text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) { return text }
        if data.starts(with: [0xFE, 0xFF]), let text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) { return text }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        if let text = String(data: data, encoding: .isoLatin1) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    /// The same bytes as valid UTF-8, so JSON written in another encoding still decodes.
    public static func utf8(_ data: Data) -> Data {
        if String(data: data, encoding: .utf8) != nil, !data.starts(with: [0xEF, 0xBB, 0xBF]) { return data }
        return Data(string(from: data).utf8)
    }
}

public extension String {
    /// Names as people should read them: HTML entities decoded, double-encoded UTF-8 repaired.
    var cleanedText: String { decodingHTMLEntities.repairingMojibake }

    /// "CafÃ©" (UTF-8 read as Windows-1252) back to "Café". Left alone unless the repair is clean.
    var repairingMojibake: String {
        let markers = ["Ã", "Â", "â€", "Ä", "Å"]
        guard markers.contains(where: contains) else { return self }
        guard let bytes = data(using: .windowsCP1252) ?? data(using: .isoLatin1),
              let fixed = String(data: bytes, encoding: .utf8), fixed != self else { return self }
        let suspicious = { (text: String) in markers.reduce(0) { $0 + text.components(separatedBy: $1).count - 1 } }
        return suspicious(fixed) < suspicious(self) ? fixed : self
    }

    /// &amp; &lt; &gt; &quot; &#39; &apos; &nbsp; and numeric entities.
    var decodingHTMLEntities: String {
        guard contains("&") else { return self }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—",
                     "hellip": "…", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“"]
        guard let regex = try? NSRegularExpression(pattern: "&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);") else { return self }
        var result = ""
        var last = startIndex
        for match in regex.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let whole = Range(match.range, in: self), let body = Range(match.range(at: 1), in: self) else { continue }
            let entity = String(self[body])
            let replacement: String?
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                replacement = UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if entity.hasPrefix("#") {
                replacement = UInt32(entity.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = named[entity.lowercased()]
            }
            guard let replacement else { continue }
            result += self[last..<whole.lowerBound] + replacement
            last = whole.upperBound
        }
        return result + self[last...]
    }
}
