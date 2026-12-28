import Foundation

/// Books whose place was saved here but not yet sent: read with no connection, or the server away at
/// the time. Kept as a list of ids; the place itself and what was known of the server's are in the book's
/// own files (see PlaceNote). Sent when the app can reach the server, without the book being opened.
struct UnsentPlaces: Codable, Equatable {
    private(set) var ids: [String] = []
    var isEmpty: Bool { ids.isEmpty }

    mutating func add(_ id: String) { if !ids.contains(id) { ids.append(id) } }
    mutating func drop(_ id: String) { ids.removeAll { $0 == id } }

    enum Replay: Equatable {
        /// The server still has the place this device last knew: ours goes over it.
        case send
        /// Another device read on, or it can't be told: left for the offer when the book opens.
        case leave
        /// The server has this place already.
        case drop
    }

    /// What to do with `ours`, now that the server's place is known (nil: it holds none). `note`: what
    /// this device knew of the server's place when it was saved; without one the two were the same.
    static func replay(remote: PublicationLocator?, ours: PublicationLocator, note: PlaceNote?) -> Replay {
        guard let remote else {
            // A server without a place: fine for a book it never had one of; a place it had and has lost
            // (cleared elsewhere) isn't written back unasked.
            guard let known = note?.known else { return .send }
            let began = PlaceLogic.date(known.updatedAt) ?? .distantPast
            return began <= Date(timeIntervalSince1970: 86_400) ? .send : .leave
        }
        if PlaceLogic.same(remote, ours, near: 0.0005) { return .drop }
        let choice = PlaceLogic.remote(remote, local: ours, known: note?.known ?? ours, unsure: note?.unsure ?? [], moved: true, shownFor: nil)
        return choice == .ignore ? .send : .leave
    }

    /// The server's list with the places waiting here on it, as the book's own page shows them: a
    /// place kept here counts until the server has it, unless another device read after it.
    func applied(to books: [Publication], places: [String: PublicationLocator]) -> [Publication] {
        guard !isEmpty else { return books }
        return books.map { book in
            guard ids.contains(book.id), let ours = places[book.id], let total = ours.totalProgression else { return book }
            if let theirs = PlaceLogic.date(book.lastReadAt), let mine = PlaceLogic.date(ours.updatedAt), theirs > mine { return book }
            var book = book
            book.totalProgression = total
            if let at = ours.updatedAt { book.lastReadAt = at }
            return book
        }
    }

    /// The total the server is told for a stored place: rounded down short of the end (see PlaceLogic.sent).
    static func sentTotal(_ total: Double) -> Double { PlaceLogic.sent(total, atEnd: total >= 0.999) }
}
