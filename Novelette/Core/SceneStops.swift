import Foundation

// Good places to stop: where a scene ends before its chapter does. The server names each by the last
// words of the scene, which only the page's script gets to see: it finds them and says how many pages
// on they are, for the text as it is laid out now. Foundation-only, for the unit tests.

/// GET /publications/{id}/stops.
struct SceneStopList: Codable, Hashable {
    var publicationId: String?
    var stops: [SceneStop]?
}

struct SceneStop: Codable, Hashable {
    var position: Int
    var resourceId: String?
    /// The scene's last words, which stand once in their section. Never shown or spoken.
    var anchor: String
    /// Where they do in its plain text, in characters.
    var start: Int?
    var end: Int?

    /// How far through the section's text they begin, for a page whose text has them twice: its white
    /// space is laid out in another way.
    func fraction(of length: Int?) -> Double? {
        guard let start, let length, length > 0, (0...length).contains(start) else { return nil }
        return Double(start) / Double(length)
    }
}

/// What the page says of the next one: screens from the one being read, where 0 is that one itself.
struct StopAhead: Equatable {
    var ahead: Int
    /// Scrolling: the same to the chapter's end. With pages the reader counts them itself.
    var chapterEnd: Int? = nil
}

enum StopLogic {
    /// The line for it. Only one nearer than the chapter's end is worth a word, as that is a good place
    /// already; and without a count that is certain there is none. `pagesLeft`: in the chapter.
    static func line(_ stop: StopAhead?, pagesLeft: Int?, scrolling: Bool) -> String? {
        guard let stop, stop.ahead >= 0, let end = scrolling ? stop.chapterEnd : pagesLeft, stop.ahead < end else { return nil }
        switch (stop.ahead, scrolling) {
        case (0, false): return "Good stop on this page"
        case (0, true): return "Good stop on this screen"
        case (1, false): return "Good stop in 1 page"
        case (1, true): return "Good stop in 1 screen"
        case (let n, false): return "Good stop in \(n) pages"
        case (let n, true): return "Good stop in \(n) screens"
        }
    }
}

/// What is kept on this device of one book's stops.
struct SceneStopShelf: Codable, Equatable {
    private(set) var stops: [SceneStop] = []

    /// The server speaks of the section being read and the one after it, and of all of them once the
    /// book is finished: those are replaced, the others stay.
    mutating func take(_ fresh: [SceneStop], reading position: Int) {
        let spoken = Set(fresh.map(\.position)).union([position, position + 1])
        stops.removeAll { spoken.contains($0.position) }
        var seen: Set<String> = []
        stops += fresh.filter { !$0.anchor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert("\($0.position)|\($0.anchor)").inserted }
        stops.sort { ($0.position, $0.end ?? 0, $0.anchor) < ($1.position, $1.end ?? 0, $1.anchor) }
    }

    /// With the book's download, which has no place of its own.
    init(all: [SceneStop] = []) { if !all.isEmpty { take(all, reading: all[0].position) } }

    func has(_ position: Int) -> Bool { stops.contains { $0.position == position } }
}

/// When to ask: in each section once, and now and then again where it had none, as they may still be
/// on their way.
struct StopReach {
    private var asked: (position: Int, at: Date)?
    static let again: TimeInterval = 600

    mutating func next(position: Int, has: Bool, now: Date = Date()) -> Bool {
        if let asked, asked.position == position, has || now.timeIntervalSince(asked.at) < Self.again { return false }
        asked = (position, now)
        return true
    }

    /// There was no connection: the next page asks again.
    mutating func missed() { asked = nil }
}
