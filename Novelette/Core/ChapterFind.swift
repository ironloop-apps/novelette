import Foundation

/// Find in Chapter: where words stand in the chapter's text, and which of them comes next.
enum ChapterFind {
    /// A letter typed on the way to a word can be on every line; more than these nobody goes through.
    static let most = 1000

    enum Words { case anywhere, starting, whole }

    /// A straight quote finds a curly one: a hardware keyboard types the first, chapters have the second.
    static func ranges(of query: String, in text: NSString, options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive],
                       words: Words = .anywhere) -> [NSRange] {
        let term = plain(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !term.isEmpty else { return [] }
        let body = plain(text as String) as NSString
        var found: [NSRange] = []
        var from = 0
        while from < body.length, found.count < most {
            let hit = body.range(of: term, options: options.subtracting([.backwards, .anchored]), range: NSRange(location: from, length: body.length - from))
            guard hit.location != NSNotFound, hit.length > 0 else { break }
            from = NSMaxRange(hit)
            if words != .anywhere, isLetter(body, hit.location - 1) { continue }
            if words == .whole, isLetter(body, NSMaxRange(hit)) { continue }
            found.append(hit)
        }
        return found
    }

    /// The one to begin with: the first from the top of the page on, or else the chapter's first.
    static func start(at place: Int, in found: [NSRange]) -> Int? {
        found.isEmpty ? nil : found.firstIndex { NSMaxRange($0) > place } ?? 0
    }

    /// Round and round, as the system's own Find goes.
    static func step(from at: Int?, forward: Bool, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let at else { return forward ? 0 : count - 1 }
        return (at + (forward ? 1 : count - 1)) % count
    }

    /// The same number of characters, so that a range in one is the range in the other.
    private static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            switch scalar {
            case "\u{2018}", "\u{2019}": return "'"
            case "\u{201C}", "\u{201D}": return "\""
            case "\u{00A0}": return " "
            default: return scalar
            }
        }))
    }

    private static func isLetter(_ text: NSString, _ at: Int) -> Bool {
        guard at >= 0, at < text.length, let scalar = UnicodeScalar(text.character(at: at)) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }
}

/// Another place gone to only to look: the reader's own place stays where it was, until it is read on from.
struct ChapterLook: Equatable {
    /// The chapter of the reader's place.
    var home: String
    /// "Back to …"
    var label: String
    /// Gone to from within that chapter (Find in Chapter): what is on show there isn't the place.
    var inside = false
    /// It had been read to its end when the look began, which marks it once it is left.
    var ended = false

    /// Whether a page of `id` on show may be kept as the place in it.
    func keeps(_ id: String) -> Bool { !(inside && id == home) }

    /// Read to its end and on into the next one: the novel is being read there now. Not out of the
    /// chapter searched, whose pages between were skipped.
    func ends(leaving id: String, readToEnd: Bool, forNext: Bool, back: Bool) -> Bool {
        !back && readToEnd && forNext && keeps(id)
    }

    /// Turned back to the chapter of the place. Inside it the place is a page, which this need not be.
    func ends(arrivingAt id: String) -> Bool { id == home && !inside }
}
