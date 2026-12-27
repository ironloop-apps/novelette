import Foundation

/// A volume of a series that isn't in the library, to be looked for where the book before it ends.
struct WantedVolume: Equatable, Identifiable {
    var series: String
    var number: Int
    var author: String?
    /// A later volume is in the library, so this one is sure to exist. After the last one here nobody
    /// has said that there is another.
    var known: Bool

    /// Never promises a book that may not be written.
    var buttonTitle: String { known ? "Get Book \(number)" : "Look for Book \(number)" }
    var id: String { name }
    var name: String { "Book \(number) of \(series)" }

    /// What the server is asked: the volume by its number, for series whose books are only numbered, and
    /// the series by its author, whose books have names of their own.
    var questions: [String] {
        ["\(series) \(number)", [series, author ?? ""].joined(separator: " ").trimmingCharacters(in: .whitespaces)]
    }

    /// The search by the series and the number alone, where nothing that was found is the one.
    var byName: DiscoverBook { DiscoverBook(hardcoverId: 0, title: "\(series) \(number)", author: author, source: Self.source) }

    static let source = "volume"
}

/// One of Hardcover's books, as the server finds them by words.
struct HardcoverHit: Codable, Hashable {
    var bookId: Int
    var title: String
    var authors: [String]?
    var year: Int?
    var slug: String?
    var coverUrl: String?
}

extension DiscoverBook {
    /// Hardcover's number; nil for a search by name alone.
    var number: Int? { hardcoverId > 0 ? hardcoverId : nil }
}

extension SeriesLogic {
    /// The volume to look for after this one: the first one missing before the next that is here, or the
    /// one after the last. Nil while the next is here, and where the numbers can't be trusted.
    static func wanted(after book: Publication, in all: [Publication]) -> WantedVolume? {
        let series = book.seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Numbers beyond that are years or editions.
        guard !series.isEmpty, let index = book.seriesIndex, index >= 0, index <= 100 else { return nil }
        if let next = nextVolume(after: book, in: all) {
            return next.missing.map { WantedVolume(series: series, number: $0.lowerBound, author: book.author, known: true) }
        }
        // One without a number may be the very one.
        let others = all.filter { $0.id != book.id && $0.seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == series.lowercased() }
        guard !others.contains(where: { $0.seriesIndex == nil }) else { return nil }
        return WantedVolume(series: series, number: Int(floor(index)) + 1, author: book.author, known: false)
    }

    /// The volume itself, where the server's pool names exactly one book as that number of that series, by
    /// that author, and it isn't in the library. Anything less certain is for the reader to choose.
    static func certain(_ pool: [DiscoverBook], for wanted: WantedVolume, owned: [Publication]) -> DiscoverBook? {
        func series(_ text: String?) -> String {
            let words = plain(text ?? "").split { !$0.isLetter && !$0.isNumber }
            return (words.first == "the" ? words.dropFirst() : words[...]).joined(separator: " ")
        }
        let name = series(wanted.series)
        let hits = pool.filter { $0.seriesPosition == Double(wanted.number) && !name.isEmpty && series($0.seriesTitle) == name }
        let fitting = choices(hits.map { HardcoverHit(bookId: $0.hardcoverId, title: $0.title, authors: $0.author.map { [$0] }) }, for: wanted, owned: owned)
        guard fitting.count == 1, var book = hits.first(where: { $0.hardcoverId == fitting[0].hardcoverId }) else { return nil }
        // It was asked for, not picked for the reader.
        (book.source, book.reason) = (WantedVolume.source, nil)
        return book
    }

    /// The books that may be the volume: by its author, and not in the library. The server doesn't say
    /// which volume each is, so the reader picks; one with the number in its title comes first.
    static func choices(_ found: [HardcoverHit], for wanted: WantedVolume, owned: [Publication]) -> [DiscoverBook] {
        let author = names(wanted.author ?? "")
        let mine = owned.map { titles($0.title) }
        var seen = Set<Int>()
        let fitting = found.filter { hit in
            guard hit.bookId > 0, seen.insert(hit.bookId).inserted else { return false }
            let title = titles(hit.title)
            guard !mine.contains(where: { $0.full == title.full || $0.full == title.short || $0.short == title.full }) else { return false }
            guard !author.isEmpty, let by = hit.authors, !by.isEmpty else { return true }
            return by.contains { other in
                let words = names(other)
                return !words.isEmpty && words.intersection(author).count >= min(2, words.count, author.count)
            }
        }
        func numbered(_ hit: HardcoverHit) -> Bool {
            hit.title.split { !$0.isNumber }.contains { Int($0) == wanted.number }
        }
        return (fitting.filter(numbered) + fitting.filter { !numbered($0) }).map { hit in
            DiscoverBook(hardcoverId: hit.bookId, slug: hit.slug, url: hit.slug.flatMap { $0.isEmpty ? nil : "https://hardcover.app/books/\($0)" },
                         title: hit.title, author: hit.authors?.first ?? wanted.author, year: hit.year, cover: hit.coverUrl, source: WantedVolume.source)
        }
    }

    private static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The words of a name, without initials.
    private static func names(_ text: String) -> Set<String> {
        Set(plain(text).split { !$0.isLetter }.map(String.init).filter { $0.count > 1 })
    }

    /// A title as it is, and without what follows a colon.
    private static func titles(_ text: String) -> (full: String, short: String) {
        func letters(_ s: some StringProtocol) -> String { String(plain(String(s)).filter { $0.isLetter || $0.isNumber }) }
        return (letters(text), letters(text.prefix { $0 != ":" }))
    }
}
