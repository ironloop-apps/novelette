import Foundation

// What this device keeps of one book, and what of it goes when the book is started over.
// Foundation-only, for the unit tests.

enum BookKept {
    /// The place itself.
    static let place = ["book-position", "book-section", "book-chapter", "book-place-note"]
    /// What the AI told as far as the old place, all of it on the server too. Not the ending: that
    /// is for a finished book, and starting over doesn't undo finished.
    static let told = ["ai-previously", "ai-who", "ai-relations", "cast-map", "cast-map-there", "ai-timeline", "who-earlier", "margin-notes", "world", "questions", "talk", "asks", "explain-unread"]
}

extension OfflineStore {
    /// The book is started over: its place goes, and everything told up to it, which offline would be
    /// all there is. `later`: the volumes after it, whose story so far tells this one's.
    func forgetPlace(of id: String, later: [String] = []) {
        for name in BookKept.place + BookKept.told { remove(folder: "cache", key: "\(name):\(id)") }
        for volume in later { remove(folder: "cache", key: "series:\(volume)") }
        let asks = read([LibraryAnswer].self, key: "library-asks") ?? []
        let rest = asks.filter { !($0.citations ?? []).contains { $0.publicationId == id } }
        if rest.count != asks.count { write(rest, key: "library-asks") }
    }
}
