import Foundation

// Finding a novel among all the books the server knows of, not only this library's: by a title, an
// author or what it is about, and the ones like a book that is here. Foundation-only, so it is unit
// tested in NoveletteTests/Portable.

/// One novel, as GET /api/v1/books/search and /api/v1/publications/{id}/similar list it.
struct PoolBook: Codable, Hashable, Identifiable {
    /// The server's own; not Hardcover's.
    var id: String
    var title: String
    var author: String?
    var year: Int?
    var series: String?
    var pages: Int?
    var rating: Double?
    var description: String?
    var subjects: [String]?
    var owned: Bool?
    var publicationId: String?
    /// "unread", "reading", "read", "want-to-read" or "gave-up", where the server knows.
    var status: String?
    /// One sentence on why it is like the book it was asked for.
    var why: String?

    // Its own page only (GET /api/v1/books/pool/{id}).
    var dismissed: Bool?
    var matched: Bool?
    /// "unavailable" when Hardcover couldn't be asked just now.
    var lookup: String?
    var hardcoverId: Int?
    var slug: String?
    var url: String?
    var cover: String?
}

struct PoolSearch: Codable, Equatable {
    /// False when only the words were matched, not what they mean.
    var meaning: Bool?
    var items: [PoolBook]?
}

struct SimilarBooks: Codable, Equatable {
    var meaning: Bool?
    var items: [PoolBook]?
    /// The reasons are being written: ask again in a little while.
    var writing: Bool?
}

enum PoolLogic {
    static let fewestLetters = 3
    static let longest = 500
    /// How often a list whose reasons are being written is asked for again, and for how long.
    static let again: TimeInterval = 8, patience: TimeInterval = 180

    /// The words as the server takes them; nil while there is too little (or too much) to search for.
    static func query(_ typed: String) -> String? {
        let words = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.filter(\.isLetter).count >= fewestLetters, words.unicodeScalars.count <= longest else { return nil }
        return words
    }

    /// Why what was typed isn't searched for in all books; nil when it is, or when nothing was typed.
    static func whyNot(_ typed: String) -> String? {
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query(typed) == nil else { return nil }
        return typed.unicodeScalars.count > longest ? "That's too long to search for. A sentence or two is enough."
            : "Searching all books takes at least \(fewestLetters) letters. Add the author, or what it's about."
    }

    /// Year, pages and rating on one line.
    static func meta(_ book: PoolBook) -> String {
        [book.author, book.year.flatMap { $0 > 0 ? String($0) : nil }, book.pages.flatMap { $0 > 0 ? "\($0) pages" : nil },
         ShelfLogic.rating(book.rating).map { "★ \($0)" }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// In the library with a copy that can be opened: the server also calls a book owned that has none yet.
    static func isHere(_ book: PoolBook) -> Bool { book.owned == true && !(book.publicationId ?? "").isEmpty }

    /// What the reader has of it already; nil for a book that is new here.
    static func standing(_ book: PoolBook) -> String? {
        let state: String?
        switch book.status {
        case "reading": state = "Reading"
        case "read": state = "Read"
        case "want-to-read": state = "Want to Read"
        case "gave-up": state = "Not Finished"
        default: state = nil
        }
        guard isHere(book) else { return state }
        return ["In Your Library", state].compactMap { $0 }.joined(separator: " · ")
    }

    /// As the suggestion sheet shows a book. `page` is what the server says of this one alone, once it is
    /// here; `like`: it was found as one like a book of the library.
    static func suggestion(_ book: PoolBook, page: PoolBook?, like: Bool) -> DiscoverBook {
        DiscoverBook(hardcoverId: page?.hardcoverId ?? 0, slug: page?.slug, url: page?.url, title: page?.title ?? book.title,
                     author: page?.author ?? book.author, year: page?.year ?? book.year, cover: page?.cover ?? book.cover,
                     rating: page?.rating ?? book.rating, tags: page?.subjects ?? book.subjects, source: like ? likeSource : searchSource,
                     reason: book.why, description: page?.description ?? book.description)
    }
    static let likeSource = "like", searchSource = "search"

    /// Why this one can't be fetched, in the reader's words; nil when it can.
    static func cannotGet(_ page: PoolBook) -> String? {
        if isHere(page) || (page.matched == true && (page.hardcoverId ?? 0) > 0) { return nil }
        return page.lookup == "unavailable" ? "Hardcover can't be asked right now, so this can't be fetched. Try again in a moment."
            : "Hardcover doesn't have this book, so it can't be fetched."
    }

    /// What went wrong with a search or a list, as a title and a line.
    struct Trouble: Equatable {
        var title: String
        var line: String
        /// Trying again can help.
        var retry = true
        /// No answer came, as when the app was left meanwhile: asked again by itself on the return.
        var cutOff = false
    }

    enum Request { case search, similar }

    static func trouble(_ error: Error, in request: Request) -> Trouble {
        switch error {
        case APIError.status(501): return Trouble(title: "Book Search Is Off", line: "The server's collection of books is turned off.", retry: false)
        case APIError.status(503): return Trouble(title: "Not Ready Yet", line: "The server is still collecting the books. Try again later.")
        // A search always has an answer, be it an empty one: a server that says this doesn't know the question.
        case APIError.status(404) where request == .search:
            return Trouble(title: "Update the Server", line: "Searching all books needs a newer version of it.", retry: false)
        case APIError.status(404):
            return Trouble(title: "Not Found", line: "The server doesn't have this book any more, or needs a newer version for this.", retry: false)
        case APIError.status(429): return Trouble(title: "Too Many Searches", line: "Try again in a few minutes.")
        case APIError.network: return Trouble(title: "Can't Connect", line: "The server didn't answer. Check the connection.", cutOff: true)
        case APIError.unauthorized: return Trouble(title: "Check the API Key", line: "The server didn't accept the key in Settings.", retry: false)
        case APIError.status(400) where request == .search:
            return Trouble(title: "Can't Search for That", line: "Try different words.", retry: false)
        default: return Trouble(title: request == .search ? "Couldn't Search" : "Couldn't Load", line: "The server had a problem. Try again in a moment.")
        }
    }

    /// Under a list of books like this one: nil when there is nothing to say.
    static func note(_ found: SimilarBooks, waited: TimeInterval) -> String? {
        let items = found.items ?? []
        if items.isEmpty {
            return found.meaning == false ? "There's too little about this book to compare it by." : "No books like this one were found."
        }
        if found.writing == true { return waited < patience ? "Writing why each one fits…" : "The reasons are taking a while. They'll be here later." }
        return items.contains { !($0.why ?? "").isEmpty } ? "Chosen and explained by AI" : nil
    }
}
