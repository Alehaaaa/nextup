import Foundation

public extension String {
    /// Text from addons, trackers and X-Ray as people should read it:
    /// - UTF-8 that was read as Windows-1252 or Latin-1 somewhere upstream is put back ("CafÃ©" → "Café",
    ///   "Ã±" → "ñ", "â€™" → "’");
    /// - HTML entities are decoded ("&amp;" → "&", "&#39;" → "'", "&eacute;" → "é").
    var readable: String {
        var text = self
        if text.contains(where: { "ÃÂâÅÄ".contains($0) }) {
            for encoding in [String.Encoding.windowsCP1252, .isoLatin1] {
                if let bytes = text.data(using: encoding), let fixed = String(data: bytes, encoding: .utf8), fixed != text {
                    text = fixed
                    break
                }
            }
        }
        if text.contains("&") { text = text.decodingHTMLEntities() }
        return text
    }

    private func decodingHTMLEntities() -> String {
        var result = ""
        var rest = self[...]
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            guard let semi = rest[amp...].firstIndex(of: ";"), rest.distance(from: amp, to: semi) <= 10 else {
                result += "&"
                rest = rest[rest.index(after: amp)...]
                continue
            }
            let entity = String(rest[rest.index(after: amp)..<semi])
            if let decoded = Self.decode(entity) {
                result += decoded
            } else {
                result += rest[amp...semi]
            }
            rest = rest[rest.index(after: semi)...]
        }
        return result + rest
    }

    private static func decode(_ entity: String) -> String? {
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            return UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        if entity.hasPrefix("#") {
            return UInt32(entity.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        return named[entity]
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "aacute": "á", "eacute": "é", "iacute": "í", "oacute": "ó", "uacute": "ú", "ntilde": "ñ",
        "Aacute": "Á", "Eacute": "É", "Iacute": "Í", "Oacute": "Ó", "Uacute": "Ú", "Ntilde": "Ñ",
        "agrave": "à", "egrave": "è", "ograve": "ò", "auml": "ä", "ouml": "ö", "uuml": "ü", "ccedil": "ç",
        "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "hellip": "…", "ndash": "–", "mdash": "—",
    ]
}
