import Foundation

// "The Clues You Missed": what a book with a hidden truth had planted, each with what a reader would
// have taken it for and what it meant. Both give the ending away, so there is not a word of them
// before the book is finished: the server says only that it isn't. Foundation-only, for the tests.

/// GET and POST /publications/{id}/clues.
struct BookClues: Codable, Hashable {
    struct Spot: Codable, Hashable {
        var position: Int
        var resourceId: String?
        var section: String?
        var progression: Double?
        var quote: String?

        /// Opens the passage with its words marked.
        var locator: PublicationLocator? {
            resourceId.map { PublicationLocator(revisionId: "", resourceId: $0, progression: progression ?? 0, highlight: quote) }
        }
    }

    struct Clue: Codable, Hashable {
        var planted: Spot
        /// What it looked like, and what it was.
        var took: String
        var meant: String
        var shown: Spot?
    }

    /// ready, none, writing, missing or not_yet.
    var status: String
    var why: String?
    /// The best first.
    var clues: [Clue]?
    var model: String?

    /// Only these are ever spoken of. A book without clues, or one not finished, has no place for
    /// them at all: that there are any is itself a hint.
    var ready: [Clue] { status == "ready" ? clues ?? [] : [] }
    var isWriting: Bool { status == "writing" }
    var isMissing: Bool { status == "missing" }
}

/// The parts of the screen a book ends on.
enum EndingLogic {
    enum Part: String, Hashable, Identifiable {
        case ending, clues, theories, next
        var id: String { rawValue }
    }

    /// The ending first, then what led there, one's own guesses, and only then another book. A part
    /// with nothing in it is left out rather than said to be empty.
    static func parts(on: Set<AIFeature>, clues: BookClues?, theories: Int, hasNext: Bool) -> [Part] {
        var parts: [Part] = []
        if on.contains(.afterword) { parts.append(.ending) }
        if on.contains(.clues), clues?.ready.isEmpty == false { parts.append(.clues) }
        if on.contains(.theories), theories > 0 { parts.append(.theories) }
        if hasNext { parts.append(.next) }
        return parts
    }

    /// Whether there is a screen to open at all; without one the card at the end says it.
    static func hasScreen(on: Set<AIFeature>, theories: Int, hasNext: Bool) -> Bool {
        on.contains(.afterword) || on.contains(.clues) || (on.contains(.theories) && theories > 0) || hasNext
    }

    /// What the end card offers besides finishing, one tap away: the next volume, or where there is
    /// none the library's picks. Titles only; nothing of this book's ending is in either.
    enum NextDoor: Equatable {
        case volume, picks
    }

    static func nextDoor(hasNextVolume: Bool, picks: Bool) -> NextDoor? {
        hasNextVolume ? .volume : (picks ? .picks : nil)
    }

    /// Whether the card keeps a row for that door. In a series the next volume may only turn up
    /// when the library has loaded, and the card must not grow or push "Close the Book" down then;
    /// once it has, the last volume keeps no empty row.
    static func reservesNextDoor(inSeries: Bool, hasNextVolume: Bool, picks: Bool, loaded: Bool) -> Bool {
        inSeries && !loaded || hasNextVolume || picks
    }

    /// As many clues as stand on the screen itself; the others are a tap away.
    static let first = 3
}
