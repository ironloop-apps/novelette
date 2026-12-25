import Foundation

/// Justified lines, for text laid out with TextKit. The system's own justification also spreads the
/// letters of a line it finds too loose, so only the spaces are widened here (see `WordGaps`).
enum LineFill {
    /// What each gap between words gets, or nil to leave the line ragged: full already, one word
    /// only, or so loose that the gaps would be holes.
    static func extra(used: CGFloat, available: CGFloat, gaps: Int, fontSize: CGFloat) -> CGFloat? {
        guard gaps > 0 else { return nil }
        // A hair short of the edge: a line that no longer fitted would break elsewhere.
        let extra = (available - used - 0.25) / CGFloat(gaps)
        return extra > 0.02 && extra <= fontSize * 0.4 ? extra : nil
    }
}

/// A language as HTML's `lang` takes it, which hyphens need. English where a book doesn't say.
enum HTMLLanguage {
    static func tag(_ stated: String?) -> String {
        let tag = (stated ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        guard tag.range(of: "^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$", options: .regularExpression) != nil else { return "en" }
        let known = Locale.canonicalLanguageIdentifier(from: tag)
        return ["und", "mul", "zxx", "mis", ""].contains(known.lowercased()) ? "en" : known
    }
}
