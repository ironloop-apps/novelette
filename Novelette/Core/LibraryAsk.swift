import Foundation

// "Ask Your Library": one question answered from everything the reader has read, in every book.

/// A question over the whole library, and its answer with passages from several books.
struct LibraryAnswer: Codable, Hashable, Identifiable {
    struct Citation: Codable, Hashable {
        var number: Int
        var publicationId: String?
        var bookTitle: String?
        var position: Int?
        var sectionLabel: String?
        var snippet: String?
        var locator: PublicationLocator?
    }

    var id: String
    var question: String
    var status: String
    var answer: String?
    var citations: [Citation]?
    var model: String?
    var error: String?
    var createdAt: String?
    var answeredAt: String?

    var isPending: Bool { AskLogic.isPending(status) }
    var isDone: Bool { status.lowercased() == "done" }
}

enum LibraryAskLogic {
    static let examples = [
        "Which of my books had an unreliable narrator?",
        "Where did I read about a lighthouse?",
        "What have my books said about grief?",
    ]

    struct Book: Hashable, Identifiable {
        var id: String
        var title: String
        var citations: [LibraryAnswer.Citation]
    }

    /// The passages under their books, in the order the answer names them.
    static func books(_ citations: [LibraryAnswer.Citation], title: (String) -> String? = { _ in nil }) -> [Book] {
        var out: [Book] = []
        for cite in citations {
            let id = cite.publicationId ?? ""
            if let i = out.firstIndex(where: { $0.id == id }) {
                out[i].citations.append(cite)
            } else {
                out.append(Book(id: id, title: title(id) ?? cite.bookTitle ?? "A book in your library", citations: [cite]))
            }
        }
        return out
    }

    /// The marks in the text, as Ask the Book reads them.
    static func segments(_ answer: LibraryAnswer) -> [AskLogic.Segment] {
        AskLogic.segments(answer: answer.answer ?? "", citations: (answer.citations ?? []).map { BookAnswer.Citation(number: $0.number) })
    }

    /// Newest first: a list of separate questions, not a conversation.
    static func sorted(_ items: [LibraryAnswer]) -> [LibraryAnswer] {
        items.enumerated().sorted { a, b in
            let x = PlaceLogic.date(a.element.createdAt) ?? .distantPast, y = PlaceLogic.date(b.element.createdAt) ?? .distantPast
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }

    static func message(for error: APIError) -> String {
        switch error {
        case .network: return "Can't reach the server. Your question is still here."
        case .unauthorized: return "Unauthorized — check the API key in Settings."
        case .status(400): return "That question is too long."
        case .status(403): return "This is turned off in Settings, under Book AI."
        case .status(404): return "Your server doesn't have this yet. Update it and try again."
        case .status(409): return "There's nothing to look through yet. Read a little of a book first."
        case .status(429): return "Too many questions this hour. Try again later."
        case .status(501): return "Your server has no AI set up."
        default: return "The server couldn't answer right now."
        }
    }
}
