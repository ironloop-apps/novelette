import Foundation

// Catch Up: one way back into a book, after a night, after weeks, in a confusing chapter or at the
// start of the next volume. What is ready stands first. Foundation-only, for the unit tests.

enum CatchUpLogic {
    /// The sheet's parts.
    enum Part: String, Hashable, Identifiable {
        /// The last chapters' recap, ready since they were finished.
        case chapters
        /// Where, who and what led here: asked for, and written meanwhile.
        case scene
        /// What the book has asked and not answered yet.
        case open
        /// The volumes before this one.
        case earlier
        var id: String { rawValue }

        var title: String {
            switch self {
            case .chapters: return "Last Chapters"
            case .scene: return "This Scene"
            case .open: return "Still Open"
            case .earlier: return "Earlier Books"
            }
        }
    }

    /// The parts it is made of; any one switched on is reason enough for the whole.
    static let features: Set<AIFeature> = [.previously, .lost, .openQuestions, .series]

    /// What to show, what is there at once before what takes a while. The last chapters without a
    /// recap come last: all they have to say is why. `begun`: the book has been opened and read in.
    /// `questions`: it has raised some.
    static func parts(on: Set<AIFeature>, hasRecap: Bool, series: SeriesState, begun: Bool, questions: Bool = false) -> [Part] {
        let earlier = on.contains(.series) && series != .none, chapters = begun && on.contains(.previously)
        var parts: [Part] = []
        if chapters, hasRecap { parts.append(.chapters) }
        // Nothing of its own to tell yet: the book before is what one comes from.
        if earlier, !parts.contains(.chapters) { parts.append(.earlier) }
        // There at once, and short, where the scene is still being written.
        if begun, questions, on.contains(.openQuestions) { parts.append(.open) }
        if begun, on.contains(.lost) { parts.append(.scene) }
        if earlier, !parts.contains(.earlier) { parts.append(.earlier) }
        if chapters, !hasRecap { parts.append(.chapters) }
        return parts
    }

    // MARK: Coming back

    /// Whether anybody has read in the book: a date, here or from another device, or a place kept in
    /// it. A place without a date still is one, and there is something to catch up on.
    static func neverRead(lastRead: Date?, progress: Double?, finished: Bool) -> Bool {
        lastRead == nil && !finished && (progress ?? 0) <= 0
    }

    /// What the card over the page says by itself, by how long the book lay.
    enum Return: Int, Comparable {
        /// A night, or a day: nothing.
        case none
        /// A few days: two sentences.
        case brief
        /// A week: the whole recap.
        case whole
        /// Two weeks: also who matters now.
        case people

        static func < (a: Return, b: Return) -> Bool { a.rawValue < b.rawValue }
    }

    /// Only after a break: never for a book with no reading history, nor when it was opened at a
    /// chosen place.
    static func away(lastRead: Date?, now: Date = Date(), jumped: Bool) -> Return {
        guard !jumped, let time = lastRead.map(now.timeIntervalSince), time >= RecapLogic.returnGap else { return .none }
        return time >= 14 * 86_400 ? .people : time >= 7 * 86_400 ? .whole : .brief
    }

    /// The end of a recap, nearest to where the reader is: two sentences, and the one before them
    /// where they would open with somebody nobody has named ("He asked her…").
    static func ending(_ text: String, sentences wanted: Int = 2) -> String {
        let all = SectionText(text: text).sentences()
        guard all.count > wanted else { return all.joined(separator: " ") }
        var from = all.count - wanted
        while from > 0, all.count - from < wanted + 2, let first = NameToken.tokens(Array(all[from].utf8)).first, pronouns.contains(first.key) { from -= 1 }
        return all[from...].joined(separator: " ")
    }

    private static let pronouns: Set<String> = [
        "he", "she", "they", "it", "his", "her", "their", "its", "him", "them", "this", "that", "these", "those", "both", "neither", "there", "so", "but", "and", "then",
    ]

    /// The three or four people to know again: whoever the last chapters were about, then whoever
    /// the book names most.
    static func whoMatters(_ who: PublicationWho?, recap: String, most: Int = 4) -> [PublicationWho.Item] {
        let items = (who?.items ?? []).filter { ($0.kind ?? "person").lowercased() == "person" }
        guard !items.isEmpty else { return [] }
        var told: [Int: Int] = [:]
        for hit in NameIndex(items.map(PersonCardLogic.named)).hits(in: SectionText(text: recap)) { told[hit.person, default: 0] += 1 }
        let order = items.indices.sorted { a, b in
            let (x, y) = (told[a] ?? 0, told[b] ?? 0)
            if (x > 0) != (y > 0) { return x > 0 }
            let (m, n) = (items[a].mentions ?? 0, items[b].mentions ?? 0)
            return m != n ? m > n : x != y ? x > y : a < b
        }
        // Three are enough when nobody else has to do with it.
        let shown = max(3, min(most, told.count))
        return order.prefix(shown).map { items[$0] }
    }

    // MARK: The last chapters

    struct Chapter: Hashable, Identifiable {
        var position: Int
        var title: String
        /// Its recap, or one line of it under a recap that already tells them all together.
        var text: String?
        var id: Int { position }
    }

    /// The chapters the recap is about, each a way to its page. A chapter cut into several files is
    /// one of them.
    static func chapters(_ p: PublicationPreviously, order: [PublicationReadingOrderItem] = [], label: (Int) -> String? = { _ in nil }) -> [Chapter] {
        let together = p.source == "previously_on"
        var found: [Chapter] = []
        for section in p.sections ?? [] {
            let title = tidy(section.label) ?? label(section.position) ?? "Part \(section.position + 1)"
            let text = together ? order.first { $0.position == section.position }.flatMap { tidy($0.line) } : tidy(section.recap)
            if let last = found.indices.last, found[last].title == title {
                if let text { found[last].text = together ? found[last].text ?? text : [found[last].text, text].compactMap { $0 }.joined(separator: "\n\n") }
            } else {
                found.append(Chapter(position: section.position, title: title, text: text))
            }
        }
        return found
    }

    /// The recap told in one piece; nil when it comes chapter by chapter.
    static func together(_ p: PublicationPreviously) -> String? {
        let whole = p.source == "previously_on" || (p.sections ?? []).isEmpty
        return whole ? tidy(p.text) : nil
    }

    private static func tidy(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
