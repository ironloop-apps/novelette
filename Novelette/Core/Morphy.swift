import Foundation

/// WordNet's Morphy: candidate base forms for an inflected word. Irregular forms ship
/// in each dictionary's `exceptions` table; these are the regular suffix rules.
enum Morphy {
    private static let rules: [(pos: String, rules: [(String, String)])] = [
        ("verb", [("s", ""), ("ies", "y"), ("es", "e"), ("es", ""), ("ed", "e"), ("ed", ""), ("ing", "e"), ("ing", "")]),
        ("noun", [("s", ""), ("ses", "s"), ("xes", "x"), ("zes", "z"), ("ches", "ch"), ("shes", "sh"), ("men", "man"), ("ies", "y")]),
        ("adjective", [("er", ""), ("est", ""), ("er", "e"), ("est", "e")]),
    ]

    /// Strips edge punctuation and a possessive, which no dictionary lists.
    static func normalise(_ raw: String) -> String {
        var word = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isWordChar: (Character) -> Bool = { $0.isLetter || $0.isNumber }
        while let first = word.first, !isWordChar(first) { word.removeFirst() }
        while let last = word.last, !isWordChar(last) { word.removeLast() }
        for suffix in ["'s", "’s"] where word.hasSuffix(suffix) { word.removeLast(2) }
        return word
    }

    /// Candidates for one part of speech, longest suffix first so "ies" beats "s".
    static func candidates(_ word: String, pos: String) -> [String] {
        guard let set = rules.first(where: { $0.pos == pos })?.rules else { return [] }
        var found: [String] = []
        for (suffix, replacement) in set.sorted(by: { $0.0.count > $1.0.count }) {
            guard word.hasSuffix(suffix), word.count > suffix.count else { continue }
            let candidate = String(word.dropLast(suffix.count)) + replacement
            if candidate.count > 1, !found.contains(candidate) { found.append(candidate) }
        }
        return found
    }

    /// Every candidate across parts of speech, with the word itself first.
    static func allCandidates(_ word: String) -> [String] {
        var seen = [word]
        for pos in ["verb", "noun", "adjective"] {
            for c in candidates(word, pos: pos) where !seen.contains(c) { seen.append(c) }
        }
        return seen
    }
}

