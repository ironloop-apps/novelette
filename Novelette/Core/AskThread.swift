import Foundation

// One Ask: a conversation about the book, with the questions asked one by one before there was one
// in it by their dates. The server keeps the two apart (/talk and /asks); nothing of either is
// dropped here. Foundation-only, so it is unit tested in NoveletteTests/Portable.

/// One question and its answer, wherever the server keeps it.
struct AskEntry: Hashable, Identifiable {
    enum Kind: Hashable {
        /// Part of the conversation: the answers after it know of it, and it can be deleted.
        case turn
        /// Asked on its own.
        case question
    }

    var kind: Kind
    var turn: TalkTurn

    var id: String { Self.id(kind, turn.id) }
    static func id(_ kind: Kind, _ id: String) -> String { (kind == .turn ? "turn:" : "question:") + id }

    init(_ turn: TalkTurn) { (kind, self.turn) = (.turn, turn) }

    init(_ answer: BookAnswer) {
        kind = .question
        turn = TalkTurn(id: answer.id, publicationId: answer.publicationId, question: answer.question, status: answer.status, answer: answer.answer,
                        citations: answer.citations, model: answer.model, error: answer.error, createdAt: answer.createdAt, answeredAt: answer.answeredAt)
    }
}

enum AskThreadLogic {
    /// How the next question goes.
    enum Way: Equatable {
        /// On from what was said before.
        case conversation
        /// On its own: the conversation is off, missing from the server, or full.
        case single
    }

    /// `pending`: the conversation's last question is still being answered. A new one then goes on
    /// its own, so it need not wait; without that path it waits as before.
    static func way(talks: Bool, asks: Bool, full: Bool, pending: Bool = false) -> Way? {
        if talks, !full { return pending && asks ? .single : .conversation }
        return asks ? .single : nil
    }

    /// The questions that may be shown at the reader's place, and how many are held back until they
    /// get there again. The server doesn't say where one was asked, but an answer names the
    /// passages it comes from: none from past the place, one section back let through, as with the
    /// conversation. An answer that names none is held back with the last one that is.
    static func shown(_ questions: [BookAnswer], position: Int?, finished: Bool) -> (questions: [BookAnswer], held: Int) {
        let all = current(AskLogic.sorted(questions))
        if finished { return (all, 0) }
        func ahead(_ item: BookAnswer) -> Bool {
            guard let furthest = item.citations?.compactMap(\.position).max() else { return false }
            guard let position else { return true }
            return furthest > position && furthest - 1 > position
        }
        let last = all.lastIndex(where: ahead)
        let shown = all.enumerated().filter { i, item in
            if ahead(item) { return false }
            guard let last, i < last, item.status.lowercased() == "done" else { return true }
            return item.citations?.contains { $0.position != nil } == true
        }.map(\.element)
        return (shown, all.count - shown.count)
    }

    /// Without the failed ones that were asked again.
    private static func current(_ questions: [BookAnswer]) -> [BookAnswer] {
        questions.enumerated().filter { i, item in
            item.status.lowercased() != "failed" || !questions[(i + 1)...].contains { $0.question == item.question }
        }.map(\.element)
    }

    /// The conversation as the server orders it, with the questions between by when they were asked.
    static func entries(turns: [TalkTurn], questions: [BookAnswer]) -> [AskEntry] {
        guard !questions.isEmpty else { return turns.map { AskEntry($0) } }
        var out: [AskEntry] = []
        var rest = questions.map { (item: $0, at: RecapLogic.date($0.createdAt)) }[...]
        for turn in turns {
            let at = RecapLogic.date(turn.createdAt)
            while let next = rest.first, next.at == nil || at.map({ next.at! <= $0 }) ?? true {
                out.append(AskEntry(next.item))
                rest = rest.dropFirst()
            }
            out.append(AskEntry(turn))
        }
        return out + rest.map { AskEntry($0.item) }
    }

    /// The words of an answer to select from: without the [1] marks, which only open passages.
    static func selectable(answer: String, citations: [BookAnswer.Citation]) -> String {
        var text = AskLogic.segments(answer: answer, citations: citations).reduce("") { all, segment in
            if case .text(let words) = segment { return all + words }
            return all
        }
        while text.contains("  ") { text = text.replacingOccurrences(of: "  ", with: " ") }
        return text.replacingOccurrences(of: " .", with: ".").replacingOccurrences(of: " ,", with: ",")
    }

    /// Ways to begin, about the people of this chapter as the book names them there: `people`,
    /// those of the page first. Without any, about the story.
    static func starters(people: [String], finished: Bool) -> [String] {
        let names = people.filter { !$0.isEmpty && $0.count <= 40 }.map(PeopleGroups.inSentence)
        if finished {
            return ["What did the ending mean?", names.first.map { "How did \($0) change?" } ?? "Which character changed the most?", "What is this book really about?"]
        }
        guard let first = names.first else {
            return ["What has happened so far?", "What do you make of the story so far?", "What should I be noticing?"]
        }
        let second = names.dropFirst().first.map { "What is there between \(first) and \($0)?" } ?? "What does \(first) want?"
        return ["What do I know about \(first) so far?", second, "What should I be noticing?"]
    }

    /// Who the starters name: this page's people, then the chapter's, as the People list has them.
    static func chapterPeople(_ items: [PublicationWho.Item], here: PeopleHere) -> [String] {
        PeopleListLogic.sections(items.filter { $0.kind.map { $0.isEmpty || $0.lowercased() == "person" } ?? true }, here: here)
            .filter { $0.part == .page || $0.part == .chapter }.flatMap(\.people).map(\.name)
    }

    /// The promise at the top.
    static func promise(finished: Bool) -> String {
        finished ? "Ask anything, and go on from the answer. You've finished this book, so the whole story is open, ending included."
            : "Ask anything, and go on from the answer. It only knows what you've read so far and can't tell you what happens next."
    }

    /// Before the conversation is deleted; the questions asked on their own can't be.
    static func deleteLine(questions: Bool) -> String {
        "It goes from all your devices." + (questions ? " The questions you asked one by one stay." : "")
    }
}

/// The words in the field, and what waits behind a question brought along from somewhere else
/// ("Ask About Them", "Ask More"): nothing typed before is lost to it.
struct AskDraft: Codable, Equatable {
    var text = ""
    private(set) var brought: String?
    private(set) var aside: String?

    init(_ text: String = "") { self.text = text }

    private static func trimmed(_ text: String?) -> String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A question brought along takes the field; what was being written there comes back after it.
    mutating func bring(_ question: String) {
        guard text != question else { return }
        let mine = Self.trimmed(text)
        if !mine.isEmpty, mine != Self.trimmed(brought) {
            aside = aside.map { $0 + "\n" + mine } ?? mine
        }
        (text, brought) = (question, question)
    }

    /// The field's words have been sent.
    mutating func sent() { self = AskDraft(aside ?? "") }

    /// The sheet was closed: a question brought along and left as it was isn't kept.
    mutating func closed() {
        guard let brought, Self.trimmed(text) == Self.trimmed(brought) || Self.trimmed(text).isEmpty else { return }
        sent()
    }
}
