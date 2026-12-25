import Foundation

// Margin notes: a word, a hint or a small thing met before, explained where a first reader would
// stumble. The server writes them for what has been read, up to the page on screen; the page shows a
// quiet mark beside the line. Foundation-only, for the unit tests.

/// GET /publications/{id}/notes.
struct MarginNoteList: Codable, Hashable {
    var publicationId: String?
    var notes: [MarginNote]?
}

struct MarginNote: Codable, Hashable, Identifiable {
    /// Where the detail was met before.
    struct Earlier: Codable, Hashable {
        var position: Int
        var resourceId: String?
        var section: String?
        var quote: String?
    }

    var position: Int
    var resourceId: String?
    /// The words it belongs to, which stand once in their section.
    var anchor: String
    var start: Int? = nil
    var end: Int? = nil
    /// word, knowledge, allusion, phrase or earlier.
    var kind: String
    var text: String
    var earlier: Earlier? = nil
    var model: String? = nil

    var id: String { "\(position)|\(anchor)" }

    /// What sort of note it is, in a word or two over it.
    var title: String {
        switch kind.lowercased() {
        case "word": return "Word"
        case "knowledge": return "Good to Know"
        case "allusion": return "Allusion"
        case "phrase": return "Phrase"
        case "earlier": return "Met Before"
        default: return "Note"
        }
    }
}

/// What is kept on this device of one book's notes, so they are there offline.
struct MarginNoteShelf: Codable, Equatable {
    private(set) var notes: [MarginNote] = []

    /// All of them, or with `position` those of one section. (Of another version of the book they
    /// do no harm: a note whose words the page doesn't find has no mark.)
    mutating func take(_ fresh: [MarginNote], position: Int? = nil) {
        if let position {
            notes.removeAll { $0.position == position }
            notes += fresh.filter { $0.position == position }
        } else {
            notes = fresh
        }
        var seen: Set<String> = []
        notes = notes.filter { !$0.anchor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.text.isEmpty && seen.insert($0.id).inserted }
            .sorted { ($0.position, $0.start ?? 0, $0.anchor) < ($1.position, $1.start ?? 0, $1.anchor) }
    }
}

/// When to ask for more. The server tells one page beyond the saved place, so it is asked again
/// about every page read, and never twice for the same one.
struct MarginNoteReach: Equatable {
    /// The section last asked about, and the characters into it.
    private var asked: (position: Int, at: Double)?

    static func == (a: MarginNoteReach, b: MarginNoteReach) -> Bool { a.asked?.position == b.asked?.position && a.asked?.at == b.asked?.at }

    /// A short page's worth of characters.
    static let step = 700.0

    enum Ask: Equatable { case nothing, all, section(Int) }

    /// The first time everything, which also brings what was read on another device.
    mutating func next(position: Int, progression: Double, length: Int?) -> Ask {
        let at = progression * Double(max(length ?? 20_000, 1))
        guard let last = asked else { asked = (position, at); return .all }
        // Another section: the one left has been read to its end by then.
        if last.position != position { asked = (position, at); return .all }
        guard abs(at - last.at) >= Self.step else { return .nothing }
        asked = (position, at)
        return .section(position)
    }

    /// It couldn't be asked: the next page asks again.
    mutating func missed() { asked = nil }
}
