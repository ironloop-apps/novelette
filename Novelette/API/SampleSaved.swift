import Foundation

/// The sample server's list of saved words and highlights. `-savedElsewhere`: another device has put two
/// highlights in it, one of them in a file the book no longer has.
enum SampleSaved {
    private static let lock = NSLock()
    private static var list: [(seq: Int, record: J)] = elsewhere
    private static var count = 2

    static func answer(_ method: String, since: Int, _ body: J) -> J {
        lock.lock(); defer { lock.unlock() }
        guard method == "POST" else {
            let news = list.filter { $0.seq > since }
            return ["items": news.map(\.record), "next": news.last?.seq ?? since, "whole": since == 0, "more": false]
        }
        for d in body["deleted"] as? [J] ?? [] {
            guard let id = d["id"] as? String else { continue }
            put(id, ["id": id, "deleted": true])
        }
        for e in body["entries"] as? [J] ?? [] {
            guard let id = e["id"] as? String else { continue }
            put(id, e)
        }
        return ["joined": J(), "deleted": [String](), "refused": [String]()]
    }

    private static func put(_ id: String, _ record: J) {
        list.removeAll { $0.record["id"] as? String == id }
        count += 1
        list.append((seq: count, record: record))
    }

    private static var elsewhere: [(seq: Int, record: J)] {
        guard ProcessInfo.processInfo.arguments.contains("-savedElsewhere") else { return [] }
        let noted: J = ["id": "5D0C9C2E-6B0B-4C56-9B55-0E8E0A3C7A01", "kind": "passage", "word": "the streets were still on fire",
                        "publicationTitle": "The Ember Cartographer", "createdAt": Sample.iso(hoursAgo: 5),
                        "chapter": ["novelId": "n-ember", "chapterId": "n-ember-c1", "title": "Chapter 1", "offset": 400] as J,
                        "note": "Written on the phone", "noteAt": Sample.iso(hoursAgo: 4)]
        let gone: J = ["id": "5D0C9C2E-6B0B-4C56-9B55-0E8E0A3C7A02", "kind": "passage", "word": "a line the new file left out",
                       "publicationId": "b-1", "publicationTitle": "Notes from a Lighthouse", "resourceId": "res-old", "progression": 0.4,
                       "quoteHighlight": "a line the new file left out", "createdAt": Sample.iso(hoursAgo: 90), "placeLost": true]
        return [(seq: 1, record: noted), (seq: 2, record: gone)]
    }
}
