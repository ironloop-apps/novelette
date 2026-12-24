import Foundation

// "Talk About the Book": one conversation per book. The server holds the spoiler rules (an answer
// uses only what was read, and one from further on than the reader is now is held back); here are
// the shapes, the wording, and the same rule for the copy kept on this device.

/// Where in the book something was said or written.
struct BookPlaceMark: Codable, Hashable {
    var finished: Bool?
    var position: Int?
    var sectionLabel: String?
    var locator: PublicationLocator?

    var label: String? {
        let text = sectionLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}

/// One question and its answer.
struct TalkTurn: Codable, Hashable, Identifiable {
    var id: String
    var publicationId: String?
    var question: String
    var status: String
    var answer: String?
    var citations: [BookAnswer.Citation]?
    var place: BookPlaceMark?
    var model: String?
    var error: String?
    var createdAt: String?
    var answeredAt: String?

    var isPending: Bool { AskLogic.isPending(status) }
    var isDone: Bool { status.lowercased() == "done" }
}

/// GET /publications/{id}/talk.
struct TalkThread: Codable, Hashable {
    var publicationId: String?
    var finished: Bool?
    var turns: [TalkTurn]?
    /// Turns from further on in the book than the reader is now.
    var hidden: Int?
    var maxTurns: Int?
}

enum TalkLogic {
    static let maxLength = AskLogic.maxQuestionLength

    /// The turns this device may show without asking the server: none from past the reader's
    /// place, as they may have started the book over since. One section back is let through, as
    /// the server does, so looking something up doesn't empty the conversation.
    static func visible(_ turns: [TalkTurn], position: Int?, finished: Bool) -> [TalkTurn] {
        if finished { return turns }
        guard let position else { return [] }
        return turns.filter { turn in
            guard let place = turn.place, place.finished != true, let at = place.position else { return false }
            return at - 1 <= position
        }
    }

    /// The server's list with anything newer this device has: a turn just sent, or one that
    /// settled while the list was on its way.
    static func merge(_ server: [TalkTurn], here: [TalkTurn], sentSince: Set<String> = []) -> [TalkTurn] {
        let known = Dictionary(here.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = server.map { turn -> TalkTurn in
            if let mine = known[turn.id], !mine.isPending, turn.isPending, !sentSince.contains(turn.id) { return mine }
            return turn
        }
        let listed = Set(server.map(\.id))
        out += here.filter { sentSince.contains($0.id) && !listed.contains($0.id) }
        return out
    }

    /// Said in place of the field when nothing more can be asked.
    static func full(_ thread: TalkThread?) -> Bool {
        guard let thread, let most = thread.maxTurns else { return false }
        return (thread.turns?.count ?? 0) + (thread.hidden ?? 0) >= most
    }

    static func hiddenLine(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return (count == 1 ? "1 message is" : "\(count) messages are")
            + " from further on in the book than you are now. \(count == 1 ? "It comes" : "They come") back when you get there."
    }

    /// The promise at the top of the conversation.
    static func promise(finished: Bool) -> String {
        finished ? "A conversation, back and forth. You've finished this book, so the whole story is open, ending included."
            : "A conversation, back and forth. It only knows what you've read so far and can't tell you what happens next."
    }

    static func starters(finished: Bool) -> [String] {
        finished ? ["What did the ending mean?", "Which character changed the most?", "What is this book really about?"]
            : ["What do you make of the story so far?", "Why did they do that?", "What should I be noticing?"]
    }

    /// A heading before a turn asked in another part than the one before it.
    static func heading(_ turns: [TalkTurn], at index: Int) -> String? {
        func name(_ turn: TalkTurn) -> String? {
            turn.place?.finished == true ? "After finishing" : turn.place?.label.map { "In \($0)" }
        }
        guard turns.indices.contains(index), let mine = name(turns[index]) else { return nil }
        return index > 0 && name(turns[index - 1]) == mine ? nil : mine
    }

    static func message(for error: APIError) -> String {
        switch error {
        case .network: return "Can't reach the server. Your message is still here."
        case .unauthorized: return "Unauthorized — check the API key in Settings."
        case .status(400): return "That message is too long."
        case .status(403): return "Talking about books is turned off in Settings, under Book AI."
        case .status(404): return "Your server doesn't have this yet. Update it and try again."
        case .status(409): return "It isn't ready for another message yet. Read a little, or wait for the last answer."
        case .status(429): return "Too many messages this hour. Try again later."
        case .status(501): return "Your server has no AI set up."
        default: return "The server couldn't answer right now."
        }
    }
}
