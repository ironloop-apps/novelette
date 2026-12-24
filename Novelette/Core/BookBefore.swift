import Foundation

// "Before You Start": what kind of read an unopened book is. Written from its description, tags
// and opening alone, so it has nothing to give away; content notes stay behind a tap.

/// GET and POST /publications/{id}/before.
struct BookBefore: Codable, Hashable {
    struct Earlier: Codable, Hashable {
        var publicationId: String
        var title: String
        var position: Double?
        var finished: Bool?
    }

    /// ready, writing, none or failed.
    var status: String
    var kind: String?
    /// easy, moderate or demanding.
    var demand: String?
    var why: String?
    var contentNotes: [String]?
    /// At the reader's own pace; 0 when that isn't known.
    var hours: Double?
    var seriesTitle: String?
    var seriesPosition: Double?
    /// The volumes before it that are in the library.
    var earlier: [Earlier]?
    /// One of them isn't.
    var missingEarlier: Bool?
    var model: String?
    var writtenAt: String?

    var isReady: Bool { status == "ready" }
    var isWriting: Bool { status == "writing" }
}

enum BeforeLogic {
    /// Only for a book nobody has begun.
    static func offered(_ book: Publication) -> Bool { book.finished != true && (book.totalProgression ?? 0) <= 0 }

    static func demand(_ raw: String?) -> String? {
        switch raw {
        case "easy": return "Easy Going"
        case "moderate": return "Takes Some Attention"
        case "demanding": return "Demanding"
        default: return nil
        }
    }

    /// Under the row on the book's page.
    static func subtitle(_ before: BookBefore?) -> String {
        let facts = [demand(before?.demand), BriefLogic.readingTime(before?.hours)].compactMap { $0 }
        return facts.isEmpty ? "What kind of read it is, with nothing given away" : facts.joined(separator: " · ")
    }

    /// "Book 3 of The Lighthouse Years".
    static func place(_ before: BookBefore) -> String? {
        guard let series = before.seriesTitle, !series.isEmpty else { return nil }
        guard let number = before.seriesPosition, number > 0 else { return "Part of \(series)" }
        return "Book \(number.chapterLabel) of \(series)"
    }

    /// What to know about the volumes before it; nil for a first one.
    static func order(_ before: BookBefore) -> String? {
        guard (before.seriesPosition ?? 0) > 1 else { return nil }
        let earlier = before.earlier ?? []
        let unread = earlier.filter { $0.finished != true }
        if before.missingEarlier == true { return "An earlier book isn't in your library." }
        if earlier.isEmpty { return nil }
        return unread.isEmpty ? "You've finished the books before it." : "You haven't finished every book before it."
    }

    static func message(for error: APIError) -> String {
        switch error {
        case .network: return "Can't reach the server. This needs a connection the first time."
        case .unauthorized: return "Unauthorized — check the API key in Settings."
        case .status(403): return "This is turned off in Settings, under Book AI."
        case .status(404): return "Your server doesn't have this yet. Update it and try again."
        case .status(501): return "Your server has no AI set up."
        default: return failed
        }
    }

    static let failed = "The server couldn't write this right now."
}
