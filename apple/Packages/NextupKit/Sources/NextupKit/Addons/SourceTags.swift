import Foundation

/// Words or tags the user types to prefer sources (ranked higher) or ignore them (hidden),
/// matched against a stream's release text the same way the traits are read.
public enum SourceTags {
    /// What was typed, cleaned: split on commas, trimmed, without blanks or tags already in `existing`
    /// (ignoring case).
    public static func parse(_ input: String, existing: [String] = []) -> [String] {
        var seen = Set(existing.map { $0.lowercased() })
        var tags: [String] = []
        for part in input.split(separator: ",") {
            let tag = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { continue }
            tags.append(tag)
        }
        return tags
    }

    /// True when `tag` is in `text` as a whole word or phrase, ignoring case. Spaces, dots, dashes and
    /// underscores between words match each other, so "web dl" finds "WEB-DL" and "dd 5.1" finds "DD.5.1".
    public static func matches(_ tag: String, in text: String) -> Bool {
        let words = tag.split(whereSeparator: { " ._-".contains($0) })
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty else { return false }
        let pattern = #"(?<![\p{L}\p{N}])"# + words.joined(separator: #"[ ._\-]+"#) + #"(?![\p{L}\p{N}])"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// How many of `tags` the text has.
    public static func count(_ tags: [String], in text: String) -> Int {
        tags.reduce(0) { $0 + (matches($1, in: text) ? 1 : 0) }
    }

    /// True when the text has any of `tags`.
    public static func containsAny(_ tags: [String], in text: String) -> Bool {
        tags.contains { matches($0, in: text) }
    }
}

public extension StremioStream {
    /// Everything addons say about the stream (name, title, description, filename), one per line.
    var releaseText: String {
        [name, title, description, behaviorHints?.filename].compactMap { $0 }.joined(separator: "\n")
    }
}
