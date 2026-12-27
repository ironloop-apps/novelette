import XCTest
@testable import Novelette

/// How This World Works, Still Open and the good places to stop.
final class NotebookTests: XCTestCase {
    private func spot(_ position: Int, _ at: Double = 0) -> BookClues.Spot { BookClues.Spot(position: position, resourceId: "r\(position)", progression: at) }

    private func entry(_ id: String, _ topic: String? = "magic", name: String = "Lanterns", text: String = "They burn cold.", told: Int = 1,
                       earlier: [(String, Int)] = []) -> BookWorld.Entry {
        BookWorld.Entry(id: id, topic: topic, name: name, text: text, told: spot(told), earlier: earlier.map { BookWorld.Version(text: $0.0, told: spot($0.1)) })
    }

    // MARK: How this world works

    func testTheWorldDecodesAsTheServerSends() throws {
        let json = """
        {"status": "ready", "model": "claude", "writtenAt": "2026-12-01T10:00:00Z", "entries": [
          {"id": "a", "topic": "rule", "name": "The toll", "text": "Two coins each way.",
           "told": {"position": 3, "resourceId": "r3", "section": "Three", "progression": 0.4, "quote": "two coins, and two back"},
           "earlier": [{"text": "A coin.", "told": {"position": 1, "resourceId": "r1", "section": "One", "progression": 0.1, "quote": "a coin"}}]},
          {"id": "b", "topic": "weather", "name": "Red rain", "text": "It stains.", "told": {"position": 2}}]}
        """
        let world = try JSONDecoder().decode(BookWorld.self, from: Data(json.utf8))
        XCTAssertEqual(WorldLogic.offer(world), .ready)
        XCTAssertEqual(WorldLogic.groups(WorldLogic.shown(world)).map(\.topic), [.rule, .other], "a topic of a later server is under the last")
        XCTAssertEqual(world.entries?.first?.told.locator?.highlight, "two coins, and two back")
        XCTAssertNil(world.entries?.last?.told.locator, "opened by its section")
        XCTAssertEqual(try JSONDecoder().decode(BookWorld.self, from: JSONEncoder().encode(world)), world, "kept for offline")
    }

    func testOnlyABookThatExplainsSomethingOffersIt() {
        func offer(_ status: String, _ entries: [BookWorld.Entry]? = nil) -> WorldLogic.Offer { WorldLogic.offer(BookWorld(status: status, entries: entries)) }
        XCTAssertEqual(WorldLogic.offer(nil), .hidden, "an older server")
        XCTAssertEqual(offer("ready", [entry("a")]), .ready)
        XCTAssertEqual(offer("ready", []), .hidden, "nothing explained so far")
        XCTAssertEqual(offer("ready", [entry("a", text: "  ")]), .hidden)
        XCTAssertEqual(offer("writing"), .writing)
        XCTAssertEqual(offer("writing", [entry("a")]), .ready, "what is there can be read meanwhile")
        for status in ["none", "missing", "resting", ""] { XCTAssertEqual(offer(status, [entry("a")]), .hidden, status) }
    }

    func testByTopicAndSearched() {
        let entries = [entry("a", "place", name: "Café Orrery", text: "Open at night."), entry("b", "MAGIC"), entry("c", nil, name: "Salt"),
                       entry("d", "place", name: "The quay", text: "Tides come twice.", earlier: [("Nobody lands there at night.", 0)])]
        XCTAssertEqual(WorldLogic.groups(entries).map(\.topic), [.magic, .place, .other])
        XCTAssertEqual(WorldLogic.groups(entries)[1].entries.map(\.id), ["a", "d"], "in the book's order")
        func found(_ query: String) -> [String] { WorldLogic.groups(entries, query: query).flatMap(\.entries).map(\.id) }
        XCTAssertEqual(found("cafe"), ["a"])
        XCTAssertEqual(found(" NIGHT "), ["a", "d"], "also in what was known before")
        XCTAssertEqual(found("night quay"), ["d"], "all of the words, wherever they stand")
        XCTAssertEqual(found("submarine"), [])
        XCTAssertEqual(found("  ").count, 4)
    }

    func testEarlierVersionsNewestFirst() {
        XCTAssertEqual(WorldLogic.earlier(entry("a", earlier: [("first", 0), ("second", 1), (" ", 1)])).map(\.text), ["second", "first"])
        XCTAssertEqual(WorldLogic.earlierTitle(1), "What You Knew Before")
        XCTAssertEqual(WorldLogic.earlierTitle(2), "What You Knew Before (2)")
        XCTAssertEqual(WorldLogic.shown(BookWorld(status: "ready", entries: [entry("a"), entry("a")])).count, 1)
    }

    /// Offline and back at an earlier place: what was known there, and nothing since.
    func testAKeptWorldIsCutAtThePlace() throws {
        let world = BookWorld(status: "ready", entries: [entry("a", text: "third", told: 6, earlier: [("first", 1), ("second", 4)]), entry("b", told: 5), entry("c", told: 0)])
        XCTAssertEqual(world.furthest, 6)
        XCTAssertEqual(NotebookLogic.boundary(world, position: 5), 7, "never less than it tells")
        XCTAssertEqual(NotebookLogic.boundary(world, position: 9), 9)
        XCTAssertEqual(NotebookLogic.boundary(BookWorld(status: "ready"), position: nil), 0)
        func at(_ wanted: Int?, revision: String = "r") -> BookWorld? {
            NotebookLogic.usable(world, boundary: 7, cachedRevision: "r", wanted: wanted, revision: revision)
        }
        XCTAssertEqual(at(7), world)
        XCTAssertEqual(at(.max), world)
        let back = try XCTUnwrap(at(5)?.entries)
        XCTAssertEqual(back.map(\.text), ["second", "They burn cold."], "the version of then; the section being read isn't told yet")
        XCTAssertEqual(back.map(\.id), ["a", "c"])
        XCTAssertEqual(back[0].told.position, 4)
        XCTAssertEqual(back[0].earlier?.map(\.text), ["first"])
        XCTAssertEqual(at(0)?.entries, [])
        XCTAssertNil(at(nil), "the place isn't known")
        XCTAssertNil(at(7, revision: "another"))
    }

    // MARK: Still open

    func testQuestionsAndTheWayToAllOfThem() throws {
        let json = """
        {"status": "ready", "open": [{"id": "1", "text": "Who rang?", "raised": {"position": 2, "section": "Two"}}],
         "answered": [{"id": "2", "text": "Whose boat?", "raised": {"position": 0}, "answer": "The ferryman's.", "answeredAt": {"position": 1}}]}
        """
        var questions = try JSONDecoder().decode(BookQuestions.self, from: Data(json.utf8))
        XCTAssertTrue(questions.hasAny)
        XCTAssertEqual(QuestionLogic.more(questions), "1 Answered Question")
        questions.answered = nil
        XCTAssertNil(QuestionLogic.more(questions), "Catch Up has it all")
        questions.open = (0..<4).map { BookQuestions.Open(id: "\($0)", text: "Why?", raised: spot(0)) }
        XCTAssertEqual(QuestionLogic.more(questions), "All 4 Questions")
        questions.status = "resting"
        XCTAssertFalse(questions.hasAny, "a status this app doesn't know")
        XCTAssertFalse(BookQuestions(status: "missing").hasAny)
        XCTAssertFalse(BookQuestions(status: "ready").hasAny)
    }

    /// The answer is further on than the reader has gone back to: the question is open again.
    func testAKeptAnswerFromLaterOnIsNotGivenAway() {
        let questions = BookQuestions(status: "ready", open: [.init(id: "late", text: "?", raised: spot(6)), .init(id: "old", text: "?", raised: spot(1))],
                                      answered: [.init(id: "answered", text: "?", raised: spot(2), answer: "!", answeredAt: spot(5)),
                                                 .init(id: "done", text: "?", raised: spot(0), answer: "!", answeredAt: spot(2))])
        XCTAssertEqual(questions.furthest, 6)
        let back = questions.told(before: 4)
        XCTAssertEqual(back.stillOpen.map(\.id), ["answered", "old"], "the newest first")
        XCTAssertEqual(back.settled.map(\.id), ["done"])
        XCTAssertFalse(questions.told(before: 0).hasAny)
    }

    /// Only who has finished the book is told that it leaves one open; started again, or taken back to
    /// unfinished, it is a question like any other.
    func testWhatTheBookLeavesOpenIsSaidAtItsEndOnly() throws {
        let json = """
        {"status": "ready", "open": [{"id": "1", "text": "Who rang?", "raised": {"position": 2}, "leftOpen": true}],
         "answered": [{"id": "2", "text": "Whose boat?", "raised": {"position": 0}, "answer": "The ferryman's.", "answeredAt": {"position": 1}}]}
        """
        let questions = try JSONDecoder().decode(BookQuestions.self, from: Data(json.utf8))
        XCTAssertTrue(questions.endsOpen)
        // As it is kept with the book's download, where no place is known, and from the reader.
        for position in [nil, 9, Int.max] {
            let boundary = NotebookLogic.boundary(questions, position: position)
            func at(_ wanted: Int) -> BookQuestions? { NotebookLogic.usable(questions, boundary: boundary, cachedRevision: "r", wanted: wanted, revision: "r") }
            XCTAssertEqual(at(.max), questions)
            let back = try XCTUnwrap(at(8))
            XCTAssertEqual(back.stillOpen.map(\.id), ["1"])
            XCTAssertFalse(back.endsOpen, "not given away before the end")
            XCTAssertEqual(back.settled.map(\.id), ["2"])
        }
        let kept = try JSONDecoder().decode(BookQuestions.self, from: JSONEncoder().encode(questions))
        XCTAssertEqual(kept, questions)
        XCTAssertFalse(BookQuestions(status: "ready", open: [.init(id: "1", text: "?", raised: spot(0))]).endsOpen)
        XCTAssertFalse(BookQuestions(status: "ready").endsOpen)
        XCTAssertEqual(QuestionLogic.leftTitle(1), "The book leaves this open")
        XCTAssertEqual(QuestionLogic.leftTitle(2), "The book leaves these open")
    }

    func testAsManySideBySideAsCanBeRead() {
        XCTAssertEqual(NotebookLogic.columns(width: 393, largeText: false), 1)
        XCTAssertEqual(NotebookLogic.columns(width: 760, largeText: false), 2)
        XCTAssertEqual(NotebookLogic.columns(width: 760, largeText: true), 1)
        XCTAssertEqual(NotebookLogic.rows([1, 2, 3], columns: 2), [[1, 2], [3]])
        XCTAssertEqual(NotebookLogic.rows([1, 2], columns: 0), [[1], [2]])
        XCTAssertEqual(NotebookLogic.rows([Int](), columns: 2), [])
    }

    // MARK: Good places to stop

    func testAStopIsSaidOnlyWhereItComesBeforeTheChaptersEnd() {
        func line(_ ahead: Int?, left: Int?) -> String? { StopLogic.line(ahead.map { StopAhead(ahead: $0) }, pagesLeft: left, scrolling: false) }
        XCTAssertEqual(line(6, left: 14), "Good stop in 6 pages")
        XCTAssertEqual(line(1, left: 2), "Good stop in 1 page")
        XCTAssertEqual(line(0, left: 1), "Good stop on this page")
        XCTAssertNil(line(6, left: 6), "the chapter ends there too")
        XCTAssertNil(line(7, left: 6))
        XCTAssertNil(line(0, left: 0))
        XCTAssertNil(line(nil, left: 14), "not found, or the text is still moving")
        XCTAssertNil(line(6, left: nil), "nobody knows how long the chapter is")
        XCTAssertNil(line(-1, left: 14), "gone by")
    }

    func testAStopWhenScrolling() {
        func line(_ ahead: Int, end: Int?) -> String? { StopLogic.line(StopAhead(ahead: ahead, chapterEnd: end), pagesLeft: 99, scrolling: true) }
        XCTAssertEqual(line(3, end: 8), "Good stop in 3 screens")
        XCTAssertEqual(line(1, end: 8), "Good stop in 1 screen")
        XCTAssertEqual(line(0, end: 1), "Good stop on this screen")
        XCTAssertNil(line(3, end: 3))
        XCTAssertNil(line(3, end: nil), "pages are no measure for it")
    }

    func testStopsAreKeptForTheSectionsNotSpokenOf() throws {
        let json = #"{"publicationId":"b","stops":[{"position":4,"resourceId":"r4","anchor":"and went to bed.","start":900,"end":916},{"position":4,"anchor":"The door shut.","end":400}]}"#
        let first = try XCTUnwrap(JSONDecoder().decode(SceneStopList.self, from: Data(json.utf8)).stops)
        var shelf = SceneStopShelf()
        shelf.take(first, reading: 4)
        XCTAssertEqual(shelf.stops.map(\.end), [400, 916], "as they stand in the book")
        shelf.take([SceneStop(position: 5, anchor: "Rain."), SceneStop(position: 5, anchor: "Rain."), SceneStop(position: 6, anchor: " ")], reading: 5)
        XCTAssertEqual(shelf.stops.map(\.position), [4, 4, 5], "each once")
        shelf.take([], reading: 4)
        XCTAssertEqual(shelf.stops, [], "taken back: the one being read and the next")
        XCTAssertEqual(SceneStopShelf(all: first).stops.count, 2)
        XCTAssertNil(try JSONDecoder().decode(SceneStopList.self, from: Data("{}".utf8)).stops)
    }

    func testStopsAreAskedForOncePerSection() {
        var reach = StopReach()
        let now = Date()
        XCTAssertTrue(reach.next(position: 3, has: true, now: now), "another device may have changed them")
        XCTAssertFalse(reach.next(position: 3, has: true, now: now.addingTimeInterval(9_000)))
        XCTAssertTrue(reach.next(position: 4, has: false, now: now))
        XCTAssertFalse(reach.next(position: 4, has: false, now: now.addingTimeInterval(60)))
        XCTAssertTrue(reach.next(position: 4, has: false, now: now.addingTimeInterval(601)), "they may have been written since")
        reach.missed()
        XCTAssertTrue(reach.next(position: 4, has: true, now: now.addingTimeInterval(602)))
    }

    func testTheSwitchesWaitForAServerThatHasThem() throws {
        let old = try JSONDecoder().decode(AISwitches.self, from: Data(#"{"enabled":true,"features":{"clues":true}}"#.utf8))
        let new = try JSONDecoder().decode(AISwitches.self, from: Data(#"{"enabled":true,"features":{"world":true,"openQuestions":true,"stops":false}}"#.utf8))
        for feature in [AIFeature.world, .openQuestions, .stops] {
            XCTAssertFalse(old.on(feature), feature.rawValue)
            XCTAssertTrue(new.known(feature), feature.rawValue)
        }
        XCTAssertTrue(new.on(.world))
        XCTAssertFalse(new.on(.stops))
    }
}
