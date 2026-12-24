import Foundation

// Rules for a book's saved place, kept Foundation-only so they are unit tested in
// NoveletteTests/Portable without Xcode.

/// Looking something up: a search result, a citation, a saved word or a footnote took the page
/// away from where the book is being read. Nothing is saved until the reader goes back, says to
/// stay, or reads on to where they were.
struct PlaceVisit: Equatable {
    /// Where the book is being read. Nil only when that place couldn't be fetched.
    var home: PublicationLocator?
    private enum Side { case before, at, after }
    /// Whether the reader has moved the page themselves since the last jump.
    private var moved = false
    /// Where the page has been seen since the last jump, against home.
    private var seen: Side?
    /// The last jump was a link in the text, which may be a note's way back to the page left.
    private var followed = false

    init(home: PublicationLocator?) { self.home = home }

    /// Another jump: reports from the page being left say nothing about the new one.
    mutating func jumped() {
        moved = false
        seen = nil
        followed = false
    }

    /// A link in the text while looking something up: a note, or the note's link back. It ends
    /// the visit only by landing at home; landing on the far side of it (the notes at the end of
    /// the book) is not reading up to it.
    mutating func followedLink() {
        moved = true
        seen = nil
        followed = true
    }

    /// The reader turned a page or scrolled.
    mutating func turned() { moved = true }

    /// Whether the page, now `total` through the book, has been read up to (or past) home.
    /// A jump alone never counts, even one that lands beyond it. `samePage`: this is the very
    /// page the reader left; a jump to words lower down on it reports a place just past its top.
    mutating func reached(_ total: Double, samePage: Bool = false) -> Bool {
        guard let homeTotal = home?.totalProgression else { return samePage && moved }
        // A link back lands on the note's number, a little below the top of the page left
        // (scrolling has no pages to compare).
        let slack = followed ? 0.005 : 0.0001
        followed = false
        let side: Side = samePage || abs(total - homeTotal) <= slack ? .at : total < homeTotal ? .before : .after
        guard moved, let seen else {
            self.seen = side
            return moved && side == .at
        }
        return seen == .at || side != seen
    }
}

enum PlaceLogic {
    /// What to do with the place the server has when the book opens on this device's own.
    enum Remote: Equatable {
        /// The same place, or an older one: this device's stands.
        case ignore
        /// Go there: the page has only just appeared and nobody has touched it.
        case adopt
        /// Ask: moving the page now would pull it out from under the reader.
        case offer
    }

    /// `shownFor`: seconds since the first page appeared, nil while it hasn't.
    /// Only a place saved later than this device's (reading on another device) counts. An older
    /// one is this device's own last save that never arrived, and would pull the reader back.
    static func remote(_ remote: PublicationLocator, local: PublicationLocator, moved: Bool, shownFor: TimeInterval?) -> Remote {
        if remote.resourceId == local.resourceId, abs((remote.progression ?? 0) - (local.progression ?? 0)) < 0.02 { return .ignore }
        if let mine = date(local.updatedAt) {
            guard let theirs = date(remote.updatedAt), theirs > mine.addingTimeInterval(5) else { return .ignore }
        }
        return !moved && (shownFor ?? 0) < 3 ? .adopt : .offer
    }

    /// A saved place's time, as this app writes it or as the server sends it (with up to
    /// nanoseconds, which the formatter does not read, so the fraction is cut to milliseconds).
    static func date(_ text: String?) -> Date? {
        guard var text else { return nil }
        if let dot = text.firstIndex(of: "."), let end = text[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) {
            let digits = text[text.index(after: dot)..<end]
            text = String(text[..<dot]) + "." + String((digits + "000").prefix(3)) + String(text[end...])
        }
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// A moment for the server, to the millisecond, so two in one second keep their order.
    static func stamp(_ date: Date) -> String {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return precise.string(from: date)
    }

    /// The page readout. With one section open at a time the numbers are the section's, and say so.
    static func pageReadout(page: Int, count: Int, section: Bool) -> String {
        "Page \(page) of \(count)" + (section ? " in section" : "")
    }
}

extension ShelfLogic {
    /// A book as the server has it, with this device's place where that is the later one: the
    /// page asks as the reader closes, often before the last save has arrived.
    static func withLatestPlace(_ fresh: Publication, here: Publication?) -> Publication {
        guard let here, here.id == fresh.id, let mine = PlaceLogic.date(here.lastReadAt),
              mine > PlaceLogic.date(fresh.lastReadAt) ?? .distantPast else { return fresh }
        var book = fresh
        book.totalProgression = here.totalProgression
        book.lastReadAt = here.lastReadAt
        return book
    }
}

extension SeriesLogic {
    /// The volume after this one among the books on the server.
    static func next(after book: Publication, in all: [Publication]) -> Publication? {
        func name(_ b: Publication) -> String? {
            let title = b.seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            return title.isEmpty ? nil : title
        }
        guard let index = book.seriesIndex, let series = name(book) else { return nil }
        return all.filter { $0.id != book.id && name($0) == series && ($0.seriesIndex ?? -1) > index }
            .min { ($0.seriesIndex ?? 0) < ($1.seriesIndex ?? 0) }
    }
}
