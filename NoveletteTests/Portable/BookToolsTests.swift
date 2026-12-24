import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Novelette

/// Talk About the Book, My Theories, Timeline, Before You Start, Word Practice, Ask Your Library.
final class BookToolsTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    // MARK: Talk

    private func turn(_ id: String, _ position: Int?, status: String = "done", finished: Bool? = nil, label: String? = nil) -> TalkTurn {
        TalkTurn(id: id, question: id, status: status, place: BookPlaceMark(finished: finished, position: position, sectionLabel: label))
    }

    func testTheKeptConversationNeverGoesPastTheReader() {
        let turns = [turn("a", 0), turn("b", 3), turn("c", 5), turn("end", nil, finished: true)]
        XCTAssertEqual(TalkLogic.visible(turns, position: 2, finished: false).map(\.id), ["a", "b"], "one section back hides nothing")
        XCTAssertEqual(TalkLogic.visible(turns, position: nil, finished: false), [], "an unknown place shows nothing")
        XCTAssertEqual(TalkLogic.visible(turns, position: 0, finished: true).count, 4)
    }

    func testTalkDecodesAndMerges() throws {
        let thread = try decode(TalkThread.self, """
        {"publicationId":"b","finished":false,"hidden":1,"maxTurns":3,"turns":[
          {"id":"1","publicationId":"b","question":"q","status":"running","citations":[],"place":{"position":2,"sectionLabel":"Part 3"},"createdAt":"2026-12-24T10:00:00Z"},
          {"id":"2","publicationId":"b","question":"q","status":"done","answer":"a [1]","citations":[{"number":1,"position":0}],"place":{"position":2,"sectionLabel":"Part 3"},"createdAt":"2026-12-24T10:00:00Z"}]}
        """)
        XCTAssertTrue(TalkLogic.full(thread), "hidden ones count too")
        let settled = turn("1", 2), sent = turn("9", 2, status: "queued")
        let merged = TalkLogic.merge(thread.turns ?? [], here: [settled, sent, turn("gone", 1)], sentSince: ["9"])
        XCTAssertEqual(merged.map(\.id), ["1", "2", "9"], "one deleted elsewhere goes, one just sent stays")
        XCTAssertTrue(merged[0].isDone, "an answer that is in isn't undone by a list from before it")
    }

    func testTalkHeadingsAndHiddenLine() {
        let turns = [turn("a", 0, label: "Part 1"), turn("b", 0, label: "Part 1"), turn("c", 1, label: "Part 2"), turn("d", nil, finished: true)]
        XCTAssertEqual(turns.indices.map { TalkLogic.heading(turns, at: $0) }, ["In Part 1", nil, "In Part 2", "After finishing"])
        XCTAssertNil(TalkLogic.hiddenLine(0))
        XCTAssertTrue(TalkLogic.hiddenLine(1)?.hasPrefix("1 message is") == true)
        XCTAssertTrue(TalkLogic.hiddenLine(3)?.hasPrefix("3 messages are") == true)
    }

    // MARK: Theories

    func testTheoriesAreJudgedOnlyAfterTheEnd() throws {
        let list = try decode(TheoryList.self, """
        {"publicationId":"b","finished":true,"maxTheories":50,"items":[
          {"id":"1","publicationId":"b","text":"x","place":null,"status":"done","verdict":"right","why":"y [1]","citations":[{"number":1}],"createdAt":"","updatedAt":""},
          {"id":"2","publicationId":"b","text":"x","place":{"position":1,"sectionLabel":"Part 2","locator":{"revisionId":"r","resourceId":"s","href":"a.xhtml","position":1,"progression":0.5}},"status":"saved","citations":[],"createdAt":"","updatedAt":""}]}
        """)
        var items = try XCTUnwrap(list.items)
        XCTAssertEqual(items[0].ruling, .right)
        XCTAssertNil(items[0].place)
        XCTAssertTrue(TheoryLogic.needsCheck(items, finished: true))
        XCTAssertFalse(TheoryLogic.needsCheck(items, finished: false))
        items[1].status = "running"
        XCTAssertNil(TheoryLogic.score(items), "no score while one is still being compared")
        items[1].status = "done"
        items[1].verdict = "open"
        XCTAssertEqual(TheoryLogic.score(items), "1 right, 1 never settled")
        items[1].status = "failed"
        XCTAssertFalse(TheoryLogic.needsCheck(items, finished: true), "a failed one waits to be asked for")
    }

    func testAGuessWrittenOfflineIsKept() {
        let local = BookTheory(id: BookTheory.localPrefix + "1", text: "mine", status: "saved")
        let merged = TheoryLogic.merge(server: [BookTheory(id: "1", text: "x", status: "saved")], here: [BookTheory(id: "old", text: "x", status: "saved"), local])
        XCTAssertEqual(merged.map(\.id), ["1", "local-1"])
        XCTAssertFalse(TheoryLogic.needsCheck([local], finished: true), "the server doesn't have it")
        XCTAssertNil(TheoryLogic.validate("  \n"))
        XCTAssertNil(TheoryLogic.validate(String(repeating: "a", count: 1001)))
        XCTAssertEqual(TheoryLogic.validate(" a "), "a")
    }

    // MARK: Timeline

    func testYouAreHereSitsAfterItsEvent() throws {
        func rows(_ here: String) throws -> [String] {
            TimelineLogic.rows(try decode(BookTimeline.self, """
            {"status":"timeline","events":[{"id":"e1","text":"a","sure":true,"position":1,"section":"Part 2","resourceId":"r"},{"id":"e2","when":"later","text":"b","sure":false,"position":0,"section":"Part 1","resourceId":"q"}]\(here)}
            """)).map(\.id)
        }
        XCTAssertEqual(try rows(#","here":{"afterId":"e1","section":"Part 2"}"#), ["event-e1", "here", "event-e2"])
        XCTAssertEqual(try rows(#","here":{"afterId":"","section":"Part 2"}"#), ["here", "event-e1", "event-e2"], "before everything told")
        XCTAssertEqual(try rows(""), ["event-e1", "event-e2"])
        XCTAssertEqual(try rows(#","here":{"afterId":"e9","section":"Part 2"}"#), ["event-e1", "event-e2"], "an event it doesn't have")
        XCTAssertFalse(try decode(BookTimeline.self, #"{"status":"in_order","events":[]}"#).isReady)
    }

    // MARK: Before You Start

    func testBeforeYouStart() throws {
        let before = try decode(BookBefore.self, """
        {"status":"ready","kind":"k","demand":"demanding","why":"w","contentNotes":["grief"],"hours":6.5,"seriesTitle":"The Lighthouse Years","seriesPosition":2,
         "earlier":[{"publicationId":"b-1","title":"Notes","position":1,"finished":false}],"missingEarlier":false,"model":"claude"}
        """)
        XCTAssertTrue(before.isReady)
        XCTAssertEqual(BeforeLogic.place(before), "Book 2 of The Lighthouse Years")
        XCTAssertEqual(BeforeLogic.order(before), "You haven't finished every book before it.")
        XCTAssertTrue(BeforeLogic.subtitle(before).hasPrefix("Demanding · "))
        XCTAssertNil(BeforeLogic.demand("heavy"), "a word the server may add later isn't shown raw")
        XCTAssertNil(BeforeLogic.place(try decode(BookBefore.self, #"{"status":"none","contentNotes":[],"hours":0,"earlier":[]}"#)))
    }

    // MARK: Words

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func card(_ id: String, due: TimeInterval) -> PracticeCard {
        PracticeCard(id: id, word: id, meaning: "m", stage: 0, reviews: 0, lapses: 0, dueAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(due)))
    }
    private func deck(_ cards: [PracticeCard]) -> PracticeDeck { PracticeDeck(due: cards, dueCount: cards.count, total: 5, withoutMeaning: 0) }

    func testScheduleFollowsTheServers() {
        let new = PracticeReview(due: now)
        XCTAssertEqual(PracticeSchedule.next(new, .good, now: now).due.timeIntervalSince(now), 86_400)
        XCTAssertEqual(PracticeSchedule.next(new, .easy, now: now).due.timeIntervalSince(now), 3 * 86_400)
        XCTAssertEqual(PracticeSchedule.next(new, .again, now: now).due.timeIntervalSince(now), 600)
        let known = PracticeReview(stage: 3, reviews: 4, lapses: 0, due: now)
        XCTAssertEqual(PracticeSchedule.next(known, .hard, now: now).stage, 3)
        XCTAssertEqual(PracticeSchedule.next(known, .again, now: now).lapses, 1)
        let early = PracticeReview(stage: 1, reviews: 1, lapses: 0, due: now.addingTimeInterval(999))
        XCTAssertEqual(PracticeSchedule.next(early, .easy, now: now).due, early.due, "before its time it keeps its date")
    }

    func testPracticeWorksOfflineAndNothingIsLost() throws {
        var state = PracticeState()
        state.merge(deck([card("a", due: -100), card("b", due: -50)]), now: now)
        XCTAssertEqual(state.due(now).map(\.card.id), ["a", "b"], "longest waiting first")
        state.answer("a", .good, answerId: "1", now: now)
        XCTAssertEqual(state.due(now).map(\.card.id), ["b"])
        // The server hasn't heard yet: its list doesn't bring the word back.
        state.merge(deck([card("a", due: -100), card("b", due: -50)]), now: now)
        XCTAssertEqual(state.due(now).map(\.card.id), ["b"])
        // It survives the app closing.
        state = try JSONDecoder().decode(PracticeState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(state.unsent.map(\.id), ["1"])
        XCTAssertEqual(state.undo(), true, "taken back before it was sent")
        XCTAssertEqual(state.due(now).map(\.card.id), ["a", "b"])
        XCTAssertTrue(state.unsent.isEmpty)
        XCTAssertNil(state.undo())
    }

    func testWordsAnsweredOrDeletedElsewhereGo() {
        var state = PracticeState()
        state.merge(deck([card("a", due: -100), card("b", due: -100)]), now: now)
        state.merge(deck([card("b", due: -100)]), now: now)
        XCTAssertEqual(state.due(now).map(\.card.id), ["b"])
        state.merge(deck([card("b", due: -100), card("c", due: -100)]), now: now, deleted: ["c"])
        XCTAssertEqual(state.due(now).map(\.card.id), ["b"], "one deleted here isn't brought back")
        state.answer("b", .again, answerId: "2", now: now)
        state.forget(["b"])
        XCTAssertTrue(state.unsent.isEmpty && state.last == nil && state.words.isEmpty)
    }

    func testTheWordIsFoundWhole() {
        let parts = PracticeLogic.parts("Startled, the art of it was lost.", word: "Art")
        XCTAssertEqual(parts?.1, "art")
        XCTAssertEqual(parts?.0, "Startled, the ")
        XCTAssertNil(PracticeLogic.parts("Startled.", word: "art"))
        XCTAssertEqual(PracticeSchedule.interval(600), "10 min")
        XCTAssertEqual(PracticeSchedule.interval(3 * 86_400), "3 days")
        XCTAssertEqual(PracticeSchedule.interval(60 * 86_400), "2 months")
    }

    // MARK: Library

    func testLibraryPassagesAreGroupedByBook() {
        let cites = [("b-1", 1), ("b-2", 2), ("b-1", 3)].map { LibraryAnswer.Citation(number: $0.1, publicationId: $0.0, bookTitle: "T" + $0.0) }
        let books = LibraryAskLogic.books(cites) { $0 == "b-2" ? "Mine" : nil }
        XCTAssertEqual(books.map(\.title), ["Tb-1", "Mine"])
        XCTAssertEqual(books[0].citations.map(\.number), [1, 3])
        let answer = LibraryAnswer(id: "1", question: "q", status: "done", answer: "Yes [2], no [7].", citations: cites)
        XCTAssertTrue(LibraryAskLogic.segments(answer).contains(.citation(2)))
        XCTAssertFalse(LibraryAskLogic.segments(answer).contains(.citation(7)), "a mark without a passage isn't a link")
    }

    // MARK: A tool switched off

    private struct Fixed: Transport {
        let status: Int
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testSwitchedOffIsNotAWrongKey() async {
        func error(_ status: Int) async -> APIError? {
            let api = APIClient(transport: Fixed(status: status), credentials: Credentials(baseURL: "https://example.org", apiKey: "k"))
            do { _ = try await api.talk(publicationId: "b"); return nil } catch { return error as? APIError }
        }
        let off = await error(403), key = await error(401)
        XCTAssertEqual(off, .status(403))
        XCTAssertEqual(key, .unauthorized)
    }
}
