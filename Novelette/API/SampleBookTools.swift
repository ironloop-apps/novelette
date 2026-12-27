import Foundation

/// The tours' Ask (its conversation), My Theories, Timeline, an unopened book's page, Word Practice
/// and written answers over the library. Answers take two polls. A question with "again" in it fails the first time.
/// `-aiState offline` breaks every connection; `-talkHidden` holds two messages back.
/// `-practiceOffline`: the answers to words can't be sent. Every book and word of it is invented.
enum SampleBookTools {
    private static let lock = NSLock()
    private static var polls: [String: Int] = [:]
    private static var count = 0

    private static func has(_ argument: String) -> Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    /// nil when the request is for another part of the sample server.
    static func answer(_ method: String, _ path: String, _ data: Data?) throws -> (Int, J)? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "api" else { return nil }
        let rest = Array(parts.dropFirst(2))
        let body = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? J) ?? [:]
        lock.lock(); defer { lock.unlock() }
        let found: (() -> (Int, J))?
        switch (rest[0], rest.count) {
        case ("publications", 3) where rest[2] == "talk": found = { talk(method, rest[1], body) }
        case ("publications", 3) where rest[2] == "theories": found = { theories(method, rest[1], body) }
        case ("publications", 4) where rest[2] == "theories": found = { check(rest[1], body) }
        case ("publications", 3) where rest[2] == "timeline": found = { (200, timeline(rest[1])) }
        case ("publications", 3) where SampleNotebook.kinds.contains(rest[2]): found = { SampleNotebook.answer(rest[2], book: rest[1]) }
        case ("publications", 3) where rest[2] == "before": found = { (200, before(method, rest[1])) }
        case ("talk", _): found = { turn(method, rest[1], retry: rest.count == 3) }
        case ("theories", _): found = { theory(method, rest[1], body) }
        case ("ask", _): found = { library(method, body) }
        case ("asks", 2) where rest[1].hasPrefix("lib-"): found = { libraryAnswer(rest[1]) }
        case ("wordbank", 2) where rest[1] == "practice": found = { (200, practice()) }
        case ("wordbank", 3) where rest[1] == "practice": found = { undoWord() }
        case ("wordbank", 4) where rest[3] == "answer": found = { answerWord(rest[2], body) }
        default: found = nil
        }
        guard let found else { return nil }
        if SampleAI.state == "offline" || (rest[0] == "wordbank" && has("-practiceOffline") && method != "GET") {
            throw URLError(.notConnectedToInternet)
        }
        return found()
    }

    private static func passage(_ number: Int, _ section: Int, _ progression: Double = 0.2) -> J {
        ["number": number, "position": section, "sectionLabel": "Part \(section + 1)", "snippet": "The lamp was lit an hour early.",
         "locator": ["revisionId": "r1", "resourceId": "res-\(section)", "progression": progression] as J]
    }

    /// True on the second look at something being written.
    private static func ready(_ id: String) -> Bool {
        polls[id, default: 0] += 1
        return polls[id, default: 0] >= 2 && Date() >= Sample.answersFrom
    }

    // MARK: Talk

    private static var turns: [String: [J]] = ["b-1": [
        ["id": "t-seed", "publicationId": "b-1", "question": "Why does she keep lighting the lamp for a ship she never sees?", "status": "done",
         "answer": "I read it as a promise more than a job [1]. She says twice that nobody asked her to. What did you make of the first letter?",
         "citations": [passage(1, 0)], "place": ["position": 0, "sectionLabel": "Part 1"] as J, "model": SampleAI.model,
         "createdAt": Sample.iso(hoursAgo: 30), "answeredAt": Sample.iso(hoursAgo: 30)],
    ]]

    private static func talk(_ method: String, _ book: String, _ body: J) -> (Int, J) {
        if SampleAsk.state == "off" { return (501, ["error": "feature off"]) }
        if SampleAsk.state == "ratelimit", method == "POST" { return (429, ["error": "too many requests"]) }
        let finished = book == "b-2"
        if method == "DELETE" { turns[book] = []; return (200, ["ok": true]) }
        if method == "POST" {
            count += 1
            var made: J = ["id": "t-\(count)", "publicationId": book, "question": body["question"] ?? "", "status": "queued", "createdAt": Sample.iso(hoursAgo: 0)]
            made["place"] = finished ? ["finished": true] as J : ["position": 1, "sectionLabel": "Part 2"] as J
            turns[book, default: []].append(made)
            return (202, made)
        }
        return (200, ["publicationId": book, "finished": finished, "turns": turns[book] ?? [], "hidden": has("-talkHidden") ? 2 : 0, "maxTurns": 100])
    }

    private static func turn(_ method: String, _ id: String, retry: Bool) -> (Int, J) {
        guard let book = turns.first(where: { $0.value.contains { $0["id"] as? String == id } })?.key,
              let i = turns[book]?.firstIndex(where: { $0["id"] as? String == id }), var found = turns[book]?[i] else { return (404, [:]) }
        if method == "DELETE" { turns[book]?.remove(at: i); return (200, ["ok": true]) }
        if retry {
            found["status"] = "queued"
            polls[id] = 100
        } else if found["status"] as? String != "done", ready(id) {
            if (found["question"] as? String ?? "").contains("again") || SampleAsk.state == "failed", polls[id, default: 0] < 100 {
                found["status"] = "failed"
            } else {
                found["status"] = "done"
                found["model"] = SampleAI.model
                found["answer"] = "So far it seems to be about waiting, and who it is for [1]. The clerk waits for orders, and Wren waits for the bells [2]. I can't say where it goes from here."
                found["citations"] = [passage(1, 0), passage(2, 1, 0.1)]
            }
        }
        turns[book]?[i] = found
        return (retry ? 202 : 200, found)
    }

    // MARK: Theories

    private static var guesses: [String: [J]] = [
        "b-1": [saved("g-1", "b-1", "The ship sank years ago and everyone in the village knows it.", 0)],
        "b-2": [saved("g-2", "b-2", "The letter will never be sent.", 0), saved("g-3", "b-2", "The orchard belongs to the keeper's sister.", 1)],
    ]

    private static func saved(_ id: String, _ book: String, _ text: String, _ section: Int) -> J {
        ["id": id, "publicationId": book, "text": text, "status": "saved", "createdAt": Sample.iso(hoursAgo: 40),
         "place": ["position": section, "sectionLabel": "Part \(section + 1)",
                   "locator": ["revisionId": "r1", "resourceId": "res-\(section)", "progression": 0.4] as J] as J]
    }

    private static func list(_ book: String) -> J {
        ["publicationId": book, "finished": book == "b-2", "items": guesses[book] ?? [], "maxTheories": 50]
    }

    private static func theories(_ method: String, _ book: String, _ body: J) -> (Int, J) {
        if method == "POST" {
            count += 1
            let made = saved("g-new-\(count)", book, body["text"] as? String ?? "", 1)
            guesses[book, default: []].append(made)
            return (201, made)
        }
        guesses[book] = (guesses[book] ?? []).enumerated().map { i, guess in
            guard guess["status"] as? String == "queued", let id = guess["id"] as? String, ready(id) else { return guess }
            return guess.merging(i == 0 ? ["status": "done", "verdict": "open", "model": SampleAI.model, "citations": [passage(1, 2, 0.8)],
                                           "why": "The last page leaves the letter on the table, and the book never says [1]."]
                                 : ["status": "done", "verdict": "wrong", "model": SampleAI.model, "citations": [passage(1, 1, 0.5)],
                                    "why": "It was the clerk's all along; the deed is in his drawer [1]."]) { $1 }
        }
        return (200, list(book))
    }

    private static func check(_ book: String, _ body: J) -> (Int, J) {
        guard book == "b-2" else { return (409, ["error": "Finish the book first."]) }
        let one = body["id"] as? String
        guesses[book] = (guesses[book] ?? []).map { guess in
            let id = guess["id"] as? String ?? ""
            guard one == nil ? guess["status"] as? String != "done" : one == id else { return guess }
            polls[id] = 0
            return guess.merging(["status": "queued"]) { $1 }
        }
        return (202, list(book))
    }

    private static func theory(_ method: String, _ id: String, _ body: J) -> (Int, J) {
        guard let book = guesses.first(where: { $0.value.contains { $0["id"] as? String == id } })?.key,
              let i = guesses[book]?.firstIndex(where: { $0["id"] as? String == id }) else { return (404, [:]) }
        if method == "DELETE" { guesses[book]?.remove(at: i); return (200, ["ok": true]) }
        guesses[book]?[i]["text"] = body["text"]
        return (200, guesses[book]?[i] ?? [:])
    }

    // MARK: Timeline

    private static func timeline(_ book: String) -> J {
        guard book == "b-1", SampleAI.hasData else { return ["status": "in_order", "events": [J]()] }
        func event(_ id: String, _ when: String, _ text: String, _ section: Int, sure: Bool = true) -> J {
            ["id": id, "when": when, "text": text, "sure": sure, "position": section, "section": "Part \(section + 1)", "resourceId": "res-\(section)"]
        }
        return ["status": "timeline", "model": SampleAI.model, "here": ["afterId": "e3", "when": "The winter of the fire", "section": "Part 2"] as J, "events": [
            event("e1", "twenty years earlier", "The first keeper leaves the lamp unlit for one night.", 1),
            event("e2", "some years later", "Wren draws the harbour before it burns.", 0, sure: false),
            event("e3", "the autumn before", "The clerk brings the commission for a city that has never burned.", 0),
            event("e4", "the spring after", "A letter is found in the counting-house wall.", 0),
        ]]
    }

    // MARK: An unopened book

    private static func before(_ method: String, _ book: String) -> J {
        var facts: J = ["contentNotes": [String](), "earlier": [J](), "missingEarlier": false, "hours": book == "b-5" ? 2.1 : 6.5]
        if book == "b-3" {
            facts["seriesTitle"] = "The Lighthouse Years"
            facts["seriesPosition"] = 2
            facts["earlier"] = [["publicationId": "b-1", "title": "Notes from a Lighthouse", "position": 1, "finished": false] as J]
        }
        // One is written already; the others when somebody asks.
        let id = "before-\(book)"
        if book != "b-4" {
            if method == "POST" { polls[id] = polls[id] ?? 0 }
            guard polls[id] != nil else { return facts.merging(["status": "none"]) { $1 } }
            guard ready(id) else { return facts.merging(["status": "writing"]) { $1 } }
        }
        return facts.merging(["status": "ready", "model": SampleAI.model, "demand": book == "b-5" ? "easy" : "moderate",
                              "kind": "A slow, quiet book told in letters and ledgers. It opens in the middle of a winter and trusts you to catch up.",
                              "why": "Two people tell it by turns, and neither says who is writing.",
                              "contentNotes": ["grief", "a storm at sea"], "writtenAt": Sample.iso(hoursAgo: 3)]) { $1 }
    }

    // MARK: Words

    private static var cards: [J] = [
        card("w-1", "lambent", "The lambent glow on the harbour wall was gone by morning.", "Softly bright, flickering without heat."),
        card("w-2", "ledger", "She closed the ledger before the clerk could read the last line.", "The book where the accounts are kept."),
        card("w-3", "northerly", "A northerly wind had shut the harbour for a week.", "Coming from the north, and cold."),
    ]
    private static var answered: [(id: String, word: String, answer: String)] = []

    private static func card(_ id: String, _ word: String, _ sentence: String, _ meaning: String) -> J {
        ["id": id, "word": word, "sentence": sentence, "bookTitle": "Notes from a Lighthouse", "publicationId": "b-1", "meaning": meaning,
         "sense": "*adjective or noun*, as a dictionary has it", "hook": "Think of the lamp in the first letter.", "model": SampleAI.model,
         "new": true, "stage": 0, "reviews": 0, "lapses": 0, "dueAt": Sample.iso(hoursAgo: 2)]
    }

    private static func practice() -> J {
        guard SampleAI.hasData else { return ["due": [J](), "dueCount": 0, "total": 0, "withoutMeaning": 0] }
        let due = cards.filter { c in !answered.contains { $0.id == c["id"] as? String } }
        var out: J = ["due": due, "dueCount": due.count, "total": cards.count, "withoutMeaning": 0]
        if due.isEmpty { out["nextDueAt"] = Sample.iso(hoursAgo: -72) }
        if let last = answered.last { out["undo"] = ["wordId": last.id, "word": last.word, "answer": last.answer, "at": Sample.iso(hoursAgo: 0)] as J }
        return out
    }

    private static func answerWord(_ id: String, _ body: J) -> (Int, J) {
        guard let card = cards.first(where: { $0["id"] as? String == id }) else { return (404, [:]) }
        let answer = body["answer"] as? String ?? ""
        answered.append((id, card["word"] as? String ?? "", answer))
        return (200, card.merging(["stage": 1, "reviews": 1, "dueAt": Sample.iso(hoursAgo: answer == "again" ? -0.17 : -72)]) { $1 })
    }

    private static func undoWord() -> (Int, J) {
        guard let last = answered.popLast(), let card = cards.first(where: { $0["id"] as? String == last.id }) else { return (409, [:]) }
        return (200, card)
    }

    // MARK: Written answers over the library

    private static var asks: [J] = []

    private static func library(_ method: String, _ body: J) -> (Int, J) {
        guard method == "POST" else { return (200, ["items": asks]) }
        count += 1
        let made: J = ["id": "lib-\(count)", "question": body["question"] ?? "", "status": "queued", "createdAt": Sample.iso(hoursAgo: 0)]
        asks.append(made)
        return (202, made)
    }

    private static func libraryAnswer(_ id: String) -> (Int, J) {
        guard let i = asks.firstIndex(where: { $0["id"] as? String == id }) else { return (404, [:]) }
        if asks[i]["status"] as? String != "done", ready(id) {
            asks[i].merge(["status": "done", "model": SampleAI.model,
                           "answer": "Two of them. The keeper lights a lamp nobody asked for [1], and in the other the orchard wall has one too [2]. A third is set by the sea [3].",
                           "citations": [passage(1, 0).merging(["publicationId": "b-1", "bookTitle": "Notes from a Lighthouse"]) { $1 },
                                         passage(2, 1).merging(["publicationId": "b-2", "bookTitle": "The Patient Orchard"]) { $1 },
                                         ["number": 3, "publicationId": "b-4", "bookTitle": "The Salt Archive", "sectionLabel": "About the book",
                                          "snippet": "A patient mystery by the sea."] as J]]) { $1 }
        }
        return (200, asks[i])
    }
}
