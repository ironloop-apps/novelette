import Foundation

// Word practice: saved words shown again at growing intervals. The words come from the server
// with their meanings; the answers are counted here at once with the server's own rules, so a
// sitting works on a train, and are sent when there is a connection.

enum PracticeAnswer: String, Codable, CaseIterable, Identifiable {
    case again, hard, good, easy
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// A word to practise, as GET /wordbank/practice sends it.
struct PracticeCard: Codable, Hashable, Identifiable {
    var id: String
    var word: String
    var lemma: String?
    var sentence: String?
    var publicationId: String?
    var bookTitle: String?
    var resourceId: String?
    var progression: Double?
    var meaning: String
    var sense: String?
    var example: String?
    var hook: String?
    var model: String?
    var stage: Int?
    var reviews: Int?
    var lapses: Int?
    var dueAt: String?
}

struct PracticeUndo: Codable, Hashable {
    var wordId: String
    var word: String?
    var answer: String?
    var at: String?
}

struct PracticeDeck: Codable {
    var due: [PracticeCard]?
    var dueCount: Int?
    var total: Int?
    var withoutMeaning: Int?
    var nextDueAt: String?
    var undo: PracticeUndo?
}

/// How a word stands, by this device's count.
struct PracticeReview: Codable, Hashable {
    var stage = 0
    var reviews = 0
    var lapses = 0
    var due: Date
}

enum PracticeSchedule {
    /// How many days a word rests after reaching a stage, as on the server.
    static let days = [0, 1, 3, 7, 14, 30, 60, 120, 240]
    static let again: TimeInterval = 600

    static func next(_ review: PracticeReview, _ answer: PracticeAnswer, now: Date) -> PracticeReview {
        var r = review
        let early = r.reviews > 0 && now < r.due
        r.reviews += 1
        // Remembering a word seen a moment ago says little: it keeps its date.
        if early, answer != .again { return r }
        switch answer {
        case .again:
            if r.stage > 0 { r.lapses += 1 }
            r.stage = 0
            r.due = now.addingTimeInterval(again)
            return r
        case .hard: r.stage = max(r.stage, 1)
        case .good: r.stage += 1
        case .easy: r.stage += 2
        }
        r.stage = min(r.stage, days.count - 1)
        r.due = now.addingTimeInterval(Double(days[r.stage]) * 86_400)
        return r
    }

    /// Under an answer: "10 min", "3 days", "2 months".
    static func interval(_ seconds: TimeInterval) -> String {
        func count(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
        if seconds < 3600 { return "\(max(1, Int((seconds / 60).rounded()))) min" }
        if seconds < 86_400 * 0.9 { return count(Int((seconds / 3600).rounded()), "hour") }
        let days = Int((seconds / 86_400).rounded())
        return days < 30 ? count(days, "day") : count(Int((Double(days) / 30).rounded()), "month")
    }
}

/// Everything practice keeps on the device.
struct PracticeState: Codable {
    struct Word: Codable, Hashable {
        var card: PracticeCard
        var review: PracticeReview
    }
    /// An answer the server hasn't got yet.
    struct Unsent: Codable, Hashable {
        var id: String
        var wordId: String
        var answer: PracticeAnswer
        /// When it was given: the server counts the word's rest from then, however late it hears.
        var at: String? = nil
    }
    /// The last answer given here, to take back.
    struct Last: Codable, Hashable {
        var id: String
        var wordId: String
        var before: PracticeReview
        var answer: PracticeAnswer
    }

    var words: [String: Word] = [:]
    var unsent: [Unsent] = []
    var last: Last?
    /// The server's own count, for words this device hasn't seen.
    var total = 0
    var withoutMeaning = 0
    var nextDueAt: String?
    var fetched = false

    /// Due now, longest waiting first.
    func due(_ now: Date) -> [Word] {
        words.values.filter { $0.review.due <= now }
            .sorted { ($0.review.due, $0.card.id) < ($1.review.due, $1.card.id) }
    }

    /// When the next word comes round, once none is due.
    func nextDue(_ now: Date) -> Date? {
        let here = words.values.map(\.review.due).filter { $0 > now }.min()
        let there = PlaceLogic.date(nextDueAt).flatMap { $0 > now ? $0 : nil }
        return [here, there].compactMap { $0 }.min()
    }

    static func review(of card: PracticeCard) -> PracticeReview {
        PracticeReview(stage: card.stage ?? 0, reviews: card.reviews ?? 0, lapses: card.lapses ?? 0,
                       due: PlaceLogic.date(card.dueAt) ?? .distantPast)
    }

    /// The server's word on one card, unless an answer to it is still on its way there.
    mutating func take(_ card: PracticeCard) {
        guard !unsent.contains(where: { $0.wordId == card.id }) else { return }
        words[card.id] = Word(card: card, review: Self.review(of: card))
    }

    /// The server's due list. `complete`: it holds every word due, so one this device thinks is
    /// due and the server doesn't was answered on another device or deleted.
    mutating func merge(_ deck: PracticeDeck, now: Date, deleted: Set<String> = []) {
        let listed = Set((deck.due ?? []).map(\.id))
        if (deck.dueCount ?? 0) <= listed.count {
            let waiting = Set(unsent.map(\.wordId))
            // A minute's grace: the two clocks don't agree to the second.
            for (id, word) in words where word.review.due <= now.addingTimeInterval(-60) && !listed.contains(id) && !waiting.contains(id) {
                words[id] = nil
            }
        }
        for card in deck.due ?? [] where !deleted.contains(card.id) { take(card) }
        total = deck.total ?? 0
        withoutMeaning = deck.withoutMeaning ?? 0
        nextDueAt = deck.nextDueAt
        fetched = true
    }

    mutating func answer(_ id: String, _ answer: PracticeAnswer, answerId: String, now: Date) {
        guard var word = words[id] else { return }
        last = Last(id: answerId, wordId: id, before: word.review, answer: answer)
        word.review = PracticeSchedule.next(word.review, answer, now: now)
        words[id] = word
        unsent.append(Unsent(id: answerId, wordId: id, answer: answer, at: PlaceLogic.stamp(now)))
    }

    /// The server wouldn't have the time an answer was given: it goes again without one.
    mutating func sendUndated(_ id: String) {
        if let i = unsent.firstIndex(where: { $0.id == id }) { unsent[i].at = nil }
    }

    /// Takes the last answer back here. True when it never left, so the server needs no telling.
    mutating func undo() -> Bool? {
        guard let last else { return nil }
        self.last = nil
        if var word = words[last.wordId] { word.review = last.before; words[last.wordId] = word }
        guard let i = unsent.lastIndex(where: { $0.id == last.id }) else { return false }
        unsent.remove(at: i)
        return true
    }

    mutating func forget(_ ids: [String]) {
        for id in ids { words[id] = nil }
        unsent.removeAll { ids.contains($0.wordId) }
        if let last, ids.contains(last.wordId) { self.last = nil }
    }
}

enum PracticeLogic {
    struct Place: Equatable {
        var publicationId: String
        var resourceId: String
        var progression: Double?
    }

    /// Where the word was saved, when both the book and the section are known.
    static func place(for card: PracticeCard) -> Place? {
        guard let pubId = card.publicationId?.trimmingCharacters(in: .whitespacesAndNewlines), !pubId.isEmpty,
              let resId = card.resourceId?.trimmingCharacters(in: .whitespacesAndNewlines), !resId.isEmpty else {
            return nil
        }
        return Place(publicationId: pubId, resourceId: resId, progression: card.progression)
    }

    /// The sentence cut around the word, to set it apart: before, the word, after. nil without it.
    static func parts(_ sentence: String, word: String) -> (String, String, String)? {
        guard !word.isEmpty else { return nil }
        var from = sentence.startIndex
        while let r = sentence.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<sentence.endIndex) {
            let before = r.lowerBound > sentence.startIndex ? sentence[sentence.index(before: r.lowerBound)] : " "
            let after = r.upperBound < sentence.endIndex ? sentence[r.upperBound] : " "
            if !before.isLetter, !after.isLetter {
                return (String(sentence[..<r.lowerBound]), String(sentence[r]), String(sentence[r.upperBound...]))
            }
            from = r.upperBound
        }
        return nil
    }

    /// The line under Practice in Words.
    static func summary(due: Int, next: Date?, waiting: Int, now: Date) -> String {
        if due > 0 { return due == 1 ? "1 word to practise" : "\(due) words to practise" }
        if let next { return "Next word \(when(next, now: now))" }
        if waiting > 0 { return "Meanings are still being written" }
        return "Save words while you read to practise them"
    }

    /// "in 8 min", "tomorrow", "in 3 days".
    static func when(_ date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now),
                                                   to: Calendar.current.startOfDay(for: date)).day ?? 0
        if seconds >= 6 * 3600, days == 1 { return "tomorrow" }
        return "in " + PracticeSchedule.interval(seconds)
    }
}
