import Foundation

// Rules for a book's saved place, kept Foundation-only so they are unit tested in
// NoveletteTests/Portable without Xcode.

/// Looking something up: a search result, a citation, a saved word or a footnote took the page
/// away from where the book is being read. Nothing is saved until the reader goes back, says to
/// stay, or reads on to where they were.
struct PlaceVisit: Equatable {
    /// Where the book is being read. Nil only when that place couldn't be fetched.
    var home: PublicationLocator?
    /// The Cast Map as it was left, where this began on it: going back opens it so again.
    private(set) var map: CastMapReturn?
    private enum Side { case before, at, after }
    /// Whether the reader has moved the page themselves since the last jump.
    private var moved = false
    /// Where the page has been seen since the last jump, against home.
    private var seen: Side?
    /// The last jump was a link in the text, which may be a note's way back to the page left.
    private var followed = false
    /// Pages read since the last jump, on a stretch past home; a page back takes one off.
    private var ahead = 0
    private var last: Double?
    /// Where the last jump landed.
    private(set) var landed: Double?
    /// A link led here: to notes at the end of the book, most likely.
    private var linked = false

    /// The section the page is in, since the last jump.
    private var section: Int?

    /// The page is in `section` now, `total` through the book. True where that is the one after what was only
    /// looked at, read on into (see ReadingOn). Only beyond home, a section being no more than a title page
    /// at times, and not from note to note.
    mutating func crossed(into section: Int, total: Double, home place: Double? = nil) -> Bool {
        defer { self.section = section }
        guard moved, let from = self.section else { return false }
        return ReadingOn.counts(atEnd: true, intoNext: section == from + 1) && isPast(total, home: place)
    }

    func isPast(_ total: Double, home place: Double? = nil) -> Bool {
        guard !linked, let home = place ?? home?.totalProgression else { return false }
        return total > home
    }

    /// Several pages read beyond home: nobody reads that far to look something up. This is where
    /// the book is being read now.
    var readOn: Bool { ahead >= Self.enough && !linked }
    static let enough = 5

    init(home: PublicationLocator?, map: CastMapReturn? = nil) { self.home = home; self.map = map }

    /// Another jump: reports from the page being left say nothing about the new one.
    /// `map`: from the Cast Map, which is then the one to come back to.
    mutating func jumped(from map: CastMapReturn? = nil) {
        if let map { self.map = map }
        moved = false
        seen = nil
        followed = false
        linked = false
        section = nil
        ahead = 0
        last = nil
    }

    /// A link in the text while looking something up: a note, or the note's link back. It ends
    /// the visit only by landing at home; landing on the far side of it (the notes at the end of
    /// the book) is not reading up to it.
    mutating func followedLink() {
        moved = true
        seen = nil
        followed = true
        linked = true
    }

    /// The reader turned a page or scrolled.
    mutating func turned() { moved = true }

    /// Whether the page, now `total` through the book, has been read up to (or past) home.
    /// A jump alone never counts, even one that lands beyond it. `samePage`: this is the very
    /// page the reader left; a jump to words lower down on it reports a place just past its top.
    /// `screen`: how much of the book one screen of scrolled text covers.
    mutating func reached(_ total: Double, home place: Double? = nil, samePage: Bool = false, screen: Double = 0) -> Bool {
        guard let homeTotal = place ?? home?.totalProgression else { return samePage && moved }
        // A link back lands on the note's number, which was anywhere on the screen left
        // (scrolling has no pages to compare).
        let above = followed ? 0.005 : 0.0001
        let below = followed ? max(0.005, screen) : 0.0001
        followed = false
        let side: Side = samePage || (total >= homeTotal - above && total <= homeTotal + below) ? .at : total < homeTotal ? .before : .after
        count(total, past: side == .after, screen: screen)
        guard moved, let seen else {
            self.seen = side
            return moved && side == .at
        }
        return seen == .at || side != seen
    }

    private mutating func count(_ total: Double, past: Bool, screen: Double) {
        defer { last = total }
        guard moved, past, let last, let landed else {
            ahead = 0
            landed = total
            return
        }
        // Scrolled text has no pages: what has gone by is measured in screens.
        if screen > 0 { ahead = Int((total - landed) / screen + 0.001) }
        else if total > last { ahead += 1 }
        else if total < last { ahead = max(0, ahead - 1) }
    }
}

/// Kept beside this device's place: what the server had when last heard from. A place read here is
/// newer than that until the server has it, however often the book is closed in between.
struct PlaceNote: Codable, Equatable {
    var known: PublicationLocator?
    /// Sent, but never answered. The server may have them.
    var unsure: [PublicationLocator] = []
}

/// The book was open while the reader was away, and may have been read on elsewhere meanwhile.
struct ComingBack: Equatable {
    /// When the reader last came back to it. Nil: it has been on the screen since it was opened.
    private(set) var at: Date?
    private var moved = Date.distantPast

    mutating func cameBack(_ now: Date) { at = now }
    /// A page turned, a scroll, a jump: whatever the reader does to the page.
    mutating func touched(_ now: Date) { moved = now }

    /// The page is as it was come back to. What was turned before going away doesn't count: that is in
    /// this device's place, which is compared by itself.
    var asFound: Bool { at.map { moved < $0 } ?? false }

    /// The server has been asked, whatever came of it. Asked again later the reader has the page before them,
    /// and is asked too.
    mutating func checked() { at = nil }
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

    /// `shownFor`: seconds since the first page appeared; nil while it hasn't, and where the reader has come
    /// back to a page left open: that one may move by itself for as long as nobody has touched it.
    /// `known`: the server's place when this device last heard it (this device's own when nil).
    /// Only a place saved later than that counts: it is another device's. One of `unsure` is this
    /// device's own save that arrived without its answer, and would pull the reader back.
    /// What was read here since is never dropped unasked.
    static func remote(_ remote: PublicationLocator, local: PublicationLocator, known: PublicationLocator? = nil,
                       unsure: [PublicationLocator] = [], moved: Bool, shownFor: TimeInterval?, near: Double = 0.02) -> Remote {
        let base = known ?? local
        if same(remote, local, near: near) || same(remote, base, near: near) { return .ignore }
        if unsure.contains(where: { same(remote, $0, near: 0.0005) }) { return .ignore }
        if let heard = date(base.updatedAt) {
            guard let theirs = date(remote.updatedAt), theirs > heard else { return .ignore }
        }
        return !moved && (shownFor ?? 0) < 3 && same(local, base, near: near) ? .adopt : .offer
    }

    /// Whether a jump left out a good part of the book: more than a tenth of it, going forward. Its
    /// last page then doesn't mean it has been read; the end card asks.
    static func skips(from: Double, to: Double) -> Bool { to - from > 0.1 }

    /// Whether a chapter picked in the contents is only looked at: where the book is being read
    /// somewhere, and in an unopened one if a good part would be left out. Made the place, all of
    /// that would count as read, and the AI tools would tell of it.
    static func onlyLooks(finished: Bool, from: Double?, to: Double?) -> Bool {
        guard !finished else { return false }
        return (from ?? 0) > 0.005 || to.map { skips(from: from ?? 0, to: $0) } ?? false
    }

    /// Whether a finished book's button begins it anew: while its place is where the story ended, which
    /// can be some way before the last page. `again`: begun anew here before, so a place near the end
    /// is read on from until the end itself.
    static func readsAgain(finished: Bool, progress: Double?, again: Bool) -> Bool {
        finished && (progress ?? 0) >= (again ? 0.995 : 0.9)
    }

    /// The progress to send. The server counts a book as finished from 99 %, which in a long one is
    /// a dozen pages before its ending; only the end itself may read as that.
    static func sent(_ total: Double, atEnd: Bool) -> Double { atEnd ? 1 : min(total, 0.989) }

    static func same(_ a: PublicationLocator, _ b: PublicationLocator, near: Double = 0.02) -> Bool {
        a.resourceId == b.resourceId && abs((a.progression ?? 0) - (b.progression ?? 0)) < near
    }

    /// How near two places in a section count as one: about two pages. A fiftieth of a section is
    /// many pages when the whole book is one.
    static func near(textLength: Int?) -> Double {
        guard let textLength, textLength > 0 else { return 0.02 }
        return min(0.02, 4000 / Double(textLength))
    }

    /// Another device's place is gone to unasked only when it is further on. One further back is a
    /// second look at an old page, or someone else on that device: that is asked about.
    static func mayAdopt(remote: Double?, local: Double?) -> Bool {
        guard let remote, let local else { return true }
        return remote >= local
    }

    /// What the way back is called after the page moved on to another device's place.
    static func backTitle(device: String) -> String { "Back to This \(device)'s Page" }

    /// Whether the server's answer means it holds no place. A server restarting (502, 503), a key
    /// it refuses or a Wi-Fi's sign-in page says nothing about the place it holds.
    static func meansNoPlace(_ error: Error) -> Bool {
        guard case .status(let code)? = error as? APIError else { return false }
        return code == 404 || code == 410
    }

    /// The section a fraction through the whole book falls in, and how far through it.
    static func section(at total: Double, lengths: [Int]) -> (index: Int, progression: Double)? {
        let sum = lengths.reduce(0, +)
        guard sum > 0 else { return nil }
        var left = min(max(total, 0), 1) * Double(sum)
        for (i, length) in lengths.enumerated() where length > 0 {
            if left < Double(length) { return (i, left / Double(length)) }
            left -= Double(length)
        }
        return lengths.lastIndex { $0 > 0 }.map { ($0, 1) }
    }

    /// A saved place's time, as this app writes it or as the server sends it (with up to
    /// nanoseconds, which the formatter does not read, so the fraction is cut to milliseconds).
    static func date(_ text: String?) -> Date? {
        guard var text else { return nil }
        if let dot = text.firstIndex(of: "."), let end = text[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) {
            let digits = text[text.index(after: dot)..<end]
            text = String(text[..<dot]) + "." + String((digits + "000").prefix(3)) + String(text[end...])
        }
        return precise.date(from: text) ?? seconds.date(from: text)
    }

    /// Made once: a list of saved words and highlights has hundreds of times to read.
    private static let precise: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static let seconds = ISO8601DateFormatter()

    /// A moment for the server, to the millisecond, so two in one second keep their order.
    static func stamp(_ date: Date) -> String { precise.string(from: date) }

    /// At the foot of the page while the controls are away.
    static func pagesLeft(_ left: Int) -> String {
        left <= 0 ? "Last page in chapter" : left == 1 ? "1 page left in chapter" : "\(left) pages left in chapter"
    }

    /// The page readout. Where the numbers are the chapter's, it says so.
    static func pageReadout(page: Int, count: Int, chapter: Bool) -> String {
        "Page \(page) of \(count)" + (chapter ? " in chapter" : "")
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
    struct NextVolume: Equatable {
        var book: Publication
        /// Whole-number volumes strictly between the current book and `book`, if any are missing.
        var missing: ClosedRange<Int>?

        var missingNotice: String? {
            guard let missing else { return nil }
            if missing.lowerBound == missing.upperBound {
                return "Book \(missing.lowerBound) isn't in your library"
            }
            return "Books \(missing.lowerBound)–\(missing.upperBound) aren't in your library"
        }

        var buttonTitle: String {
            guard missing != nil, let label = SeriesLogic.volumeLabel(book.seriesIndex) else {
                return "Read Next: \(book.title)"
            }
            return "Read Book \(label) Anyway"
        }
    }

    /// The volume after this one among the books on the server, with any missing volumes in between.
    static func nextVolume(after book: Publication, in all: [Publication]) -> NextVolume? {
        func name(_ b: Publication) -> String? {
            let title = b.seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            return title.isEmpty ? nil : title
        }
        guard let index = book.seriesIndex, let series = name(book) else { return nil }
        guard let next = all.filter({ $0.id != book.id && name($0) == series && ($0.seriesIndex ?? -1) > index })
            .min(by: { ($0.seriesIndex ?? 0) < ($1.seriesIndex ?? 0) }),
            let nextIndex = next.seriesIndex else { return nil }
        return NextVolume(book: next, missing: missing(between: index, and: nextIndex, in: all.filter { name($0) == series }))
    }

    /// Only what the numbers really say. A volume without one may be the very one that seems to be
    /// missing, and numbers far apart are years or editions rather than volumes.
    private static func missing(between index: Double, and next: Double, in series: [Publication]) -> ClosedRange<Int>? {
        guard index >= 0, next - index <= 12, !series.contains(where: { $0.seriesIndex == nil }) else { return nil }
        // Whole volumes only: whether there is a 1.5 can't be known.
        let first = Int(floor(index)) + 1, last = Int(ceil(next)) - 1
        return first <= last ? first...last : nil
    }

    /// The volume after this one among the books on the server.
    static func next(after book: Publication, in all: [Publication]) -> Publication? {
        nextVolume(after: book, in: all)?.book
    }
}
