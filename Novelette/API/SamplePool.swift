import Foundation

/// The tours' books that aren't in the library: what a search finds, one looked up, and the ones like a
/// book, whose reasons come with the second asking.
enum SamplePool {
    static let books: [J] = [
        ["id": "pool-1", "title": "The Weather Keeper's Ledger", "author": "Oona Trell", "year": 2014, "pages": 412, "rating": 4.2,
         "description": "On an island that sells its storms, the clerk who writes them down finds one that was never sold. She follows it across three harbours and a debt nobody will name.",
         "subjects": ["Fantasy", "Islands"], "owned": false],
        ["id": "pool-2", "title": "Notes from a Lighthouse", "author": "Ada Fenwick", "year": 2016, "pages": 298, "rating": 4.0,
         "description": "A keeper writes letters to a ship that never answers.", "subjects": ["Literary Fiction"], "owned": true,
         "publicationId": "b-1", "status": "reading"],
        ["id": "pool-3", "title": "Nine Lamps for Harrow Sound", "author": "Per Holm", "year": 2001, "pages": 354, "rating": 3.9,
         "description": "The last pilot of a silted-up strait is asked to bring in one more ship, by people who won't say what it carries.",
         "subjects": ["Mystery", "Sea Stories"], "owned": false],
        ["id": "pool-4", "title": "A Grammar of Tides", "author": "Lise Corran", "year": 2020, "subjects": [String](), "owned": false],
        ["id": "pool-5", "title": "What the Salt Remembers", "author": "Ruben Aske", "year": 2009, "pages": 276, "rating": 4.4,
         "description": "Three sisters inherit a salt works and the voices in it.", "subjects": ["Magical Realism"], "owned": false],
    ]

    /// The fourth isn't on Hardcover.
    static func page(_ id: String) -> J? {
        guard var book = books.first(where: { $0["id"] as? String == id }), let number = Int(id.suffix(1)) else { return nil }
        guard number != 4 else { book["matched"] = false; return book }
        book["matched"] = true
        book["hardcoverId"] = 400 + number
        book["cover"] = "sample://d-10\(number)"
        book["url"] = "https://hardcover.app/books/sample-\(number)"
        return book
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var asked = 0

    static func similar() -> J {
        lock.lock(); defer { lock.unlock() }
        asked += 1
        let why = ["pool-1": "Both follow one careful person who keeps the records of a place that lies to itself.",
                   "pool-3": "The same cold coast and the same slow dread, with a mystery that is about duty.",
                   "pool-5": "Letters and salt again, and a family that can't say what it lost."]
        let items: [J] = books.filter { why[$0["id"] as? String ?? ""] != nil }.map { book in
            var book = book
            if asked > 1 { book["why"] = why[book["id"] as? String ?? ""] }
            return book
        }
        return ["publicationId": "b-1", "meaning": true, "items": items, "writing": asked == 1]
    }
}
