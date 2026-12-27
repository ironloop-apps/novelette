import Foundation

// What a book has explained of its own world, and the questions it has left open, both as far as it has
// been read. The server never tells more than that; a copy kept for offline is cut again at the
// reader's place, which can have moved back since. Foundation-only, for the unit tests.

/// Something told up to a place in the book, which can be taken back to an earlier one.
protocol ToldSoFar: Codable {
    /// As it stood when the reader had finished the sections before `position` and no more.
    func told(before position: Int) -> Self
    /// The last section any of it is told in; nil when there is nothing of it.
    var furthest: Int? { get }
}

enum NotebookLogic {
    /// What a kept copy may show: all of it to someone at least as far on as it was made for, else what
    /// was known by then. Nothing of another version of the book, nor where the place isn't known.
    static func usable<Value: ToldSoFar>(_ kept: Value, boundary: Int, cachedRevision: String, wanted: Int?, revision: String) -> Value? {
        guard cachedRevision == revision, let wanted else { return nil }
        return boundary <= wanted ? kept : kept.told(before: wanted)
    }

    /// The sections a copy speaks of end before this one.
    static func boundary(_ value: some ToldSoFar, position: Int?) -> Int { max(position ?? 0, (value.furthest ?? -1) + 1) }

    /// Entries side by side where a line stays long enough to read: a sheet on iPad, both ways up.
    static func columns(width: Double, largeText: Bool) -> Int { width >= 640 && !largeText ? 2 : 1 }

    /// The entries of each row.
    static func rows<Item>(_ items: [Item], columns: Int) -> [[Item]] {
        let n = max(columns, 1)
        return stride(from: 0, to: items.count, by: n).map { Array(items[$0..<min($0 + n, items.count)]) }
    }

    static func before(_ a: BookClues.Spot, _ b: BookClues.Spot) -> Bool { (a.position, a.progression ?? 0) < (b.position, b.progression ?? 0) }
}

// MARK: How this world works

/// GET /publications/{id}/world.
struct BookWorld: Codable, Hashable {
    struct Version: Codable, Hashable {
        var text: String
        var told: BookClues.Spot
    }

    struct Entry: Codable, Hashable, Identifiable {
        var id: String
        var topic: String?
        var name: String
        var text: String
        /// Where its newest part is told.
        var told: BookClues.Spot
        /// What was known before, oldest first.
        var earlier: [Version]?
    }

    /// ready, none, writing or missing.
    var status: String
    var entries: [Entry]?
    var model: String?
}

extension BookWorld: ToldSoFar {
    func told(before position: Int) -> BookWorld {
        var world = self
        world.entries = (entries ?? []).compactMap { entry in
            let known = (entry.earlier ?? []).filter { $0.told.position < position }
            var entry = entry
            if entry.told.position < position {
                entry.earlier = known
            } else {
                // Not what has been added since, but what stood there before.
                guard let last = known.last else { return nil }
                entry.text = last.text
                entry.told = last.told
                entry.earlier = Array(known.dropLast())
            }
            return entry
        }
        return world
    }

    var furthest: Int? { (entries ?? []).map(\.told.position).max() }
}

enum WorldLogic {
    /// What an entry is about. One the app doesn't know yet is under the last.
    enum Topic: String, CaseIterable, Identifiable {
        case magic, science, rule, place, group, term, other
        var id: String { rawValue }

        init(server name: String?) { self = name.flatMap { Topic(rawValue: $0.lowercased()) } ?? .other }

        var title: String {
            switch self {
            case .magic: return "Magic"
            case .science: return "Science"
            case .rule: return "Rules"
            case .place: return "Places"
            case .group: return "Groups"
            case .term: return "Words"
            case .other: return "More"
            }
        }
    }

    struct Group: Identifiable, Equatable {
        var topic: Topic
        var entries: [BookWorld.Entry]
        var id: String { topic.rawValue }
    }

    /// How the book's menu has it. A book that explains nothing says nothing of it, and nor does one
    /// whose server says something this app doesn't know.
    enum Offer: Equatable { case hidden, writing, ready }

    static func offer(_ world: BookWorld?) -> Offer {
        guard let world else { return .hidden }
        switch world.status {
        case "ready": return shown(world).isEmpty ? .hidden : .ready
        case "writing": return shown(world).isEmpty ? .writing : .ready
        default: return .hidden
        }
    }

    /// Only what says something.
    static func shown(_ world: BookWorld?) -> [BookWorld.Entry] {
        var seen: Set<String> = []
        return (world?.entries ?? []).filter { !blank($0.name) && !blank($0.text) && seen.insert($0.id).inserted }
    }

    /// By topic, each in the order the book tells it; with `query`, those that have all of its words.
    static func groups(_ entries: [BookWorld.Entry], query: String = "") -> [Group] {
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        let found = words.isEmpty ? entries : entries.filter { entry in
            let text = fold(([entry.name, entry.text] + (entry.earlier ?? []).map(\.text)).joined(separator: "\n"))
            return words.allSatisfy { text.contains($0) }
        }
        return Topic.allCases.compactMap { topic in
            let own = found.filter { Topic(server: $0.topic) == topic }
            return own.isEmpty ? nil : Group(topic: topic, entries: own)
        }
    }

    /// What was known before, the newest first, over the line that unfolds it.
    static func earlier(_ entry: BookWorld.Entry) -> [BookWorld.Version] { (entry.earlier ?? []).filter { !blank($0.text) }.reversed() }

    static func earlierTitle(_ count: Int) -> String { count == 1 ? "What You Knew Before" : "What You Knew Before (\(count))" }

    static func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private static func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}

// MARK: Still open

/// GET /publications/{id}/questions, the newest first.
struct BookQuestions: Codable, Hashable {
    struct Open: Codable, Hashable, Identifiable {
        var id: String
        var text: String
        var raised: BookClues.Spot
        /// Said of a finished book only: it ends without the answer.
        var leftOpen: Bool? = nil
    }

    struct Answered: Codable, Hashable, Identifiable {
        var id: String
        var text: String
        var raised: BookClues.Spot
        var answer: String
        var answeredAt: BookClues.Spot
    }

    /// ready, writing or missing.
    var status: String
    var open: [Open]?
    var answered: [Answered]?
    var model: String?

    /// Only of an answer this app understands.
    var stillOpen: [Open] { speaks ? (open ?? []).filter { !WorldLogic.blank($0.text) } : [] }
    var settled: [Answered] { speaks ? (answered ?? []).filter { !WorldLogic.blank($0.text) && !WorldLogic.blank($0.answer) } : [] }
    var hasAny: Bool { !stillOpen.isEmpty || !settled.isEmpty }
    /// Nothing more is to come: what is open stays so.
    var endsOpen: Bool { !stillOpen.isEmpty && stillOpen.allSatisfy { $0.leftOpen == true } }
    private var speaks: Bool { status == "ready" || status == "writing" }
}

extension BookQuestions: ToldSoFar {
    /// One answered only later is open again, and that the book never answers one is known at its end only.
    func told(before position: Int) -> BookQuestions {
        var questions = self
        let raised = (answered ?? []).filter { $0.raised.position < position }
        let again = raised.filter { $0.answeredAt.position >= position }.map { Open(id: $0.id, text: $0.text, raised: $0.raised) }
        questions.answered = raised.filter { $0.answeredAt.position < position }
        let asked = (open ?? []).filter { $0.raised.position < position }.map { Open(id: $0.id, text: $0.text, raised: $0.raised) }
        questions.open = (asked + again)
            .enumerated().sorted { a, b in
                if NotebookLogic.before(b.element.raised, a.element.raised) { return true }
                return NotebookLogic.before(a.element.raised, b.element.raised) ? false : a.offset < b.offset
            }
            .map(\.element)
        return questions
    }

    /// Beyond every section where the book is known to leave one open: only who has finished it may see that.
    var furthest: Int? {
        if (open ?? []).contains(where: { $0.leftOpen == true }) { return Int.max - 1 }
        return ((open ?? []).map(\.raised.position) + (answered ?? []).map(\.answeredAt.position)).max()
    }
}

enum QuestionLogic {
    /// As many as Catch Up has itself; the others are a tap away.
    static let first = 3

    /// The way from there to all of them; nil where it has them all already.
    static func more(_ questions: BookQuestions) -> String? {
        let open = questions.stillOpen.count, settled = questions.settled.count
        if open > first { return "All \(open) Questions" }
        return settled == 0 ? nil : settled == 1 ? "1 Answered Question" : "\(settled) Answered Questions"
    }

    /// Over the ones it ends without answering.
    static func leftTitle(_ count: Int) -> String { count == 1 ? "The book leaves this open" : "The book leaves these open" }
}
