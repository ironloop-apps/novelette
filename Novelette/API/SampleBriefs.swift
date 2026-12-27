import Foundation

/// The tours' "I'm Lost", "After the Last Page", "What to Read Next", New Recommendations and the
/// Book AI switches. Everything takes a couple of polls, as a server's writer does.
/// `-refreshState failed` breaks New Recommendations.
enum SampleBriefs {
    private static let lock = NSLock()
    private static var made: [String: (json: J, polls: Int)] = [:]
    private static var count = 0
    private static var finished: Set<String> = ["b-2"]
    private static var enabled = true
    /// `-aiOff connections` starts with that switch off; several go with commas.
    private static var features: [String: Bool] = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-aiOff"), i + 1 < args.count else { return [:] }
        return Dictionary(uniqueKeysWithValues: args[i + 1].split(separator: ",").map { (String($0), false) })
    }()
    private static var refreshPolls = -1
    /// How often the recommendations were made anew: odd ones show the other books.
    private static var refreshed = 0

    private static let refreshFails: Bool = {
        let args = ProcessInfo.processInfo.arguments
        return args.firstIndex(of: "-refreshState").map { $0 + 1 < args.count && args[$0 + 1] == "failed" } ?? false
    }()

    static var showsOtherPicks: Bool { lock.lock(); defer { lock.unlock() }; return refreshed % 2 == 1 }

    static func setFinished(_ book: String, _ done: Bool) {
        lock.lock(); defer { lock.unlock() }
        if done { finished.insert(book) } else { finished.remove(book) }
    }

    // MARK: Switches

    static func switches(_ body: J? = nil) -> J {
        lock.lock(); defer { lock.unlock() }
        if let on = body?["enabled"] as? Bool { enabled = on }
        for (name, on) in body?["features"] as? [String: Bool] ?? [:] { features[name] = on }
        return ["enabled": enabled, "features": ["libraryAsk": true, "marginNotes": true, "clues": true].merging(SampleNotebook.switches) { $1 }.merging(features) { $1 }]
    }

    // MARK: The three texts

    private static func add(_ kind: String, _ json: J) -> (Int, J) {
        lock.lock(); defer { lock.unlock() }
        count += 1
        let id = "\(kind)-\(count)"
        made[id] = (json.merging(["id": id, "kind": kind, "model": SampleAI.model]) { $1 }, 0)
        return (202, ["id": id, "kind": kind, "status": "queued", "parts": [J](), "books": [J]()])
    }

    static func get(_ id: String) -> (Int, J) {
        lock.lock(); defer { lock.unlock() }
        guard var record = made[id] else { return (404, [:]) }
        record.polls += 1
        made[id] = record
        guard record.polls >= 2 else { return (200, ["id": id, "kind": record.json["kind"] ?? "", "status": "running"]) }
        return (200, record.json.merging(["status": "done"]) { $1 })
    }

    static func lost(book: String) -> (Int, J) {
        add("lost", ["publicationId": book, "parts": [
            ["title": "Where you are", "text": "On the harbour wall below the lower town, just after dusk. Wren and the clerk are waiting for the bells."],
            ["title": "Who is here", "text": "- Wren Halloway: the mapmaker, holding the unfinished chart\n- The clerk: hired her, and is hiding how little he knows"
                + (SampleCast.enabled ? "\n- \(SampleCast.newcomer): sells eels, and listens" : "")],
            ["title": "What led here", "text": "Wren's map of the northern quarter foretold a fire. The clerk asked her to chart the cold city, and the harbour is the first place on the way."],
        ] as [J]])
    }

    static func afterword(book: String) -> (Int, J) {
        lock.lock()
        let done = finished.contains(book)
        lock.unlock()
        guard done else { return (409, ["error": "finish the book first"]) }
        return add("afterword", ["publicationId": book, "parts": [
            ["title": "The ending, explained", "text": "The keeper chooses the orchard over the letter, and the last tree flowers out of season. Whether the letter was ever sent is left open on purpose."],
            ["title": "Hints along the way", "text": "- The borrowed ladder in the second part is the one found at the wall.\n- Every frost comes the night after a letter.",
             "items": [["text": "The borrowed ladder in the second part is the one found at the wall.",
                        "place": ["position": 1, "sectionLabel": "Part 2", "quote": "They walked the length of the harbour wall without speaking.",
                                  "locator": ["revisionId": "r2", "resourceId": "res-1", "href": "ch1.xhtml", "position": 1, "progression": 0.27,
                                              "highlight": "They walked the length of the harbour wall without speaking."] as J] as J] as J,
                       ["text": "Every frost comes the night after a letter."] as J] as [J]],
            ["title": "Still open", "text": "- Who paid for the lower field?"],
        ] as [J]])
    }

    /// Of a finished book: seven it planted; `-noClues`: not that kind of book.
    static func clues(book: String) -> J {
        lock.lock()
        let done = finished.contains(book)
        lock.unlock()
        guard done else { return ["status": "not_yet", "clues": [J]()] }
        guard !ProcessInfo.processInfo.arguments.contains("-noClues") else { return ["status": "none", "why": "Nothing is hidden in it.", "clues": [J]()] }
        func spot(_ position: Int, _ quote: String, _ at: Double) -> J {
            ["position": position, "resourceId": "res-\(position)", "section": "Part \(position + 1)", "progression": at, "quote": quote]
        }
        let planted = ["The map was still warm when Wren unrolled it", "It was not a question, and she did not answer it", "everyone still listened", "two people are both deciding how much to lie",
                       "along creases that had not been there a moment before", "complaining about everything, which seemed fair", "Not a good plan, but one that could be held"]
        return ["status": "ready", "model": SampleAI.model, "clues": planted.enumerated().map { i, quote -> J in
            ["planted": spot(0, quote, Double(i) * 0.04), "took": ["A mapmaker's odd habit.", "Bad manners.", "Local colour."][i % 3],
             "meant": ["She had drawn it that night, and knew what would burn.", "He had already read the letter.", "The bells were the signal all along."][i % 3],
             "shown": spot(2, Sample.prose[(i + 3) % Sample.prose.count], 0.4)]
        }]
    }

    static func nextRead(again: Bool) -> (Int, J) {
        let books: [J] = [
            ["publicationId": "b-3", "title": "Letters to the Keeper", "author": "Ada Fenwick", "estHours": 4.6,
             "why": "It picks up the winter after Notes from a Lighthouse, in the same unhurried letters.", "caution": "Very little happens for the first third."],
            ["publicationId": "b-4", "title": "The Salt Archive", "author": "Mira Okafor", "estHours": 9.2,
             "why": "A patient mystery like The Patient Orchard, with more of a puzzle to it."],
            ["publicationId": "b-5", "title": "A Map of Quiet Hours", "author": "Tomas Reyes", "estHours": 2.1,
             "why": "Short, gentle chapters if you want something finished this weekend.", "caution": "Closer to essays than to a novel."],
        ]
        return add("next_read", ["books": again ? [books[2], books[1]] : [books[0], books[1]],
                                 "parts": [["title": "In short", "text": again ? "Take A Map of Quiet Hours tonight." : "Start Letters to the Keeper tonight; take The Salt Archive when you want a puzzle."] as J]])
    }

    // MARK: New recommendations

    static func refresh(start: Bool) -> J {
        lock.lock(); defer { lock.unlock() }
        if start, refreshPolls < 0 { refreshPolls = 0 }
        var state = refreshed > 0 ? "done" : "idle"
        if refreshPolls >= 0 {
            refreshPolls += start ? 0 : 1
            state = refreshPolls == 0 ? "queued" : "running"
            if refreshPolls >= 2 {
                refreshPolls = -1
                if refreshFails { state = "failed" } else { state = "done"; refreshed += 1 }
            }
        }
        return ["state": state, "updatedAt": Sample.iso(hoursAgo: refreshed > 0 ? 0 : 20), "model": SampleAI.model]
    }
}
