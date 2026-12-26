import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Novelette

/// Ask, My Theories, Timeline, what an unopened book's page says, Word Practice, written answers.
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
        XCTAssertEqual(TalkLogic.visible(turns, position: .max, finished: false).map(\.id), ["a", "b", "c"], "read on another device only")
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
        XCTAssertTrue(TalkLogic.hiddenLine(1)?.hasPrefix("1 question is") == true)
        XCTAssertTrue(TalkLogic.hiddenLine(3)?.hasPrefix("3 questions are") == true)
    }

    func testATurnHeldBackIsNotPutBack() {
        let old = turn("old", 5), new = turn("new", 5, status: "queued")
        // Both said here; only the new one after the list was asked for.
        let sent: Set = ["old", "new"], before: Set = ["old"]
        XCTAssertEqual(TalkLogic.merge([], here: [old, new], sentSince: sent.subtracting(before)).map(\.id), ["new"])
    }

    func testWaitingGetsRarer() {
        let start = Date(timeIntervalSince1970: 0)
        var patience = AnswerPatience(since: start)
        XCTAssertEqual(patience.wait(3, now: start), 3)
        for _ in 0..<3 { patience.missed() }
        XCTAssertEqual(patience.wait(3, now: start), 24, "out of reach: further apart each time")
        for _ in 0..<20 { patience.missed() }
        XCTAssertEqual(patience.wait(3, now: start), 60, "but never more than a minute")
        patience.reached()
        XCTAssertEqual(patience.wait(3, now: start.addingTimeInterval(599)), 3)
        XCTAssertEqual(patience.wait(3, now: start.addingTimeInterval(601)), 60, "after ten minutes, once a minute")
    }

    func testAnAnswerThatCameAsItsSheetClosedIsStillToldOf() {
        let now = Date(timeIntervalSince1970: 1000)
        var glance = AnswerGlance()
        XCTAssertNil(glance.closed(now: now), "none came")
        glance.came("a", now: now)
        XCTAssertEqual(glance.closed(now: now.addingTimeInterval(0.4)), "a", "it came while the sheet slid away")
        XCTAssertNil(glance.closed(now: now.addingTimeInterval(0.5)), "told of once")
        glance.came("a", now: now)
        XCTAssertNil(glance.closed(now: now.addingTimeInterval(5)), "read in the sheet")
        glance.came("a", now: now)
        glance.came("b", now: now.addingTimeInterval(4))
        XCTAssertEqual(glance.closed(now: now.addingTimeInterval(5)), "b", "only the latest")
    }

    func testAnAnswersTimeCanBeDropped() {
        var state = PracticeState()
        state.unsent = [.init(id: "a", wordId: "w", answer: .good, at: "2026-12-24T10:00:00Z")]
        state.sendUndated("a")
        XCTAssertNil(state.unsent.first?.at)
        XCTAssertEqual(state.unsent.count, 1, "the answer itself still counts")
    }

    func testAnEmptyTimelineSaysWhy() {
        func words(_ status: String) -> String { TimelineLogic.nothing(BookTimeline(status: status)).text }
        XCTAssertTrue(words("in_order").contains("in the order it happened"))
        XCTAssertFalse(words("writing").contains("in the order it happened"))
        XCTAssertTrue(words("nothing_read").contains("first chapter"))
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

    func testALineWhenAChapterOpensElsewhereInTime() {
        func event(_ id: String, _ position: Int, _ when: String? = nil) -> BookTimeline.Event { .init(id: id, when: when, text: id, position: position) }
        // In the order it happened; the section before this one was section 2.
        let events = [event("fire", 1, "eighteen years earlier"), event("youth", 1), event("letter", 0), event("storm", 2, "that night"), event("morning", 2)]
        func line(_ after: String?, _ when: String? = nil, status: String = "timeline") -> String? {
            TimelineLogic.opening(BookTimeline(status: status, events: events, here: .init(afterId: after, when: when, section: "Part 4")))
        }
        XCTAssertEqual(line("youth", "eighteen years earlier"), "Eighteen years earlier")
        XCTAssertEqual(line("", "before the war"), "Before the war", "before everything told")
        XCTAssertEqual(line("letter"), "Earlier", "the book gives no time, but it is a step back")
        XCTAssertNil(line("morning", "the next day"), "the story goes on")
        XCTAssertNil(line("storm", "later that night"), "from anything the section before told")
        XCTAssertNil(line("youth", "That night "), "the same time as before is no news")
        XCTAssertNil(line("gone", "in the spring"), "an event this device hasn't been told of")
        XCTAssertNil(line("youth", "x", status: "in_order"))
        XCTAssertNil(TimelineLogic.opening(BookTimeline(status: "timeline", events: events)), "the server doesn't know yet")
        XCTAssertNil(TimelineLogic.opening(nil))
        let back = [event("fire", 2), event("youth", 2), event("letter", 0), event("storm", 1)]
        let present = BookTimeline(status: "timeline", events: back, here: .init(afterId: "storm", when: "Now", section: "Part 4"))
        XCTAssertEqual(TimelineLogic.opening(present), "Now", "and back again after a chapter set earlier")
        let unsaid = BookTimeline(status: "timeline", events: back, here: .init(afterId: "storm", section: "Part 4"))
        XCTAssertNil(TimelineLogic.opening(unsaid), "later, and nothing to call it by")
    }

    func testWhenToAskWhereAChapterOpens() {
        var reach = OpeningReach()
        XCTAssertFalse(reach.next(position: 3, at: 200), "the server can't know on the first lines")
        XCTAssertTrue(reach.next(position: 3, at: 1_700))
        XCTAssertFalse(reach.next(position: 3, at: 2_400), "asked once")
        XCTAssertTrue(reach.next(position: 3, at: 3_600), "and once more")
        XCTAssertFalse(reach.next(position: 3, at: 5_000))
        XCTAssertTrue(reach.next(position: 4, at: 2_000), "the next section")
        reach.missed()
        XCTAssertTrue(reach.next(position: 4, at: 2_500), "after a connection lost")
        reach.said(4)
        XCTAssertFalse(reach.next(position: 5, at: 20_000), "in the middle of a chapter it would come out of nowhere")
        XCTAssertFalse(reach.next(position: 4, at: 3_700), "said once")
    }

    // MARK: An unopened book

    func testWhatAnUnopenedBookSays() throws {
        let before = try decode(BookBefore.self, """
        {"status":"ready","kind":"k","demand":"demanding","why":"w","contentNotes":["grief"],"hours":6.5,"seriesTitle":"The Lighthouse Years","seriesPosition":2,
         "earlier":[{"publicationId":"b-1","title":"Notes","position":1,"finished":false}],"missingEarlier":false,"model":"claude"}
        """)
        XCTAssertTrue(before.isReady)
        XCTAssertEqual(BeforeLogic.order(before), "You haven't finished every book before it.")
        XCTAssertEqual(BeforeLogic.facts(before).map(\.icon), ["clock", "gauge.with.needle", "books.vertical"], "how long, how hard, and what comes before it")
        XCTAssertEqual(BeforeLogic.facts(before)[1].text, "Demanding")
        XCTAssertFalse(before.isMissing)
        XCTAssertNil(BeforeLogic.demand("heavy"), "a word the server may add later isn't shown raw")
        let none = try decode(BookBefore.self, #"{"status":"none","contentNotes":[],"hours":0,"earlier":[]}"#)
        XCTAssertEqual(BeforeLogic.facts(none), [])
        XCTAssertTrue(none.isMissing)
        XCTAssertFalse(try decode(BookBefore.self, #"{"status":"writing"}"#).isMissing)
        var read = before
        read.earlier?[0].finished = true
        XCTAssertNil(BeforeLogic.order(read), "all read: nothing to mind")
        read.missingEarlier = true
        XCTAssertEqual(BeforeLogic.order(read), "An earlier book isn't in your library.")
    }

    /// What comes after the page has opened goes to its foot, and nothing over the rows changes.
    func testWhatComesLateGoesToTheFootOfTheBooksPage() throws {
        let first = try decode(BookBefore.self, #"{"status":"none","hours":6.5}"#)
        let ready = try decode(BookBefore.self, #"{"status":"ready","kind":"k","demand":"easy","hours":7}"#)
        let opened = BeforeLogic.Opened(first)
        XCTAssertTrue(opened.hasLines)
        XCTAssertEqual(opened.late(first).facts, [])
        XCTAssertFalse(opened.late(first).written)
        XCTAssertEqual(opened.late(ready).facts, [.demand("Easy Going")], "the hours are at the top already")
        XCTAssertTrue(opened.late(ready).written)
        let known = BeforeLogic.Opened(ready)
        XCTAssertTrue(known.written)
        XCTAssertEqual(known.late(ready).facts, [], "nothing twice")
        XCTAssertFalse(known.late(ready).written)
        let slow = BeforeLogic.Opened()
        XCTAssertFalse(slow.hasLines, "nothing known: no line, and no hole")
        XCTAssertEqual(slow.late(ready).facts.count, 2)
        XCTAssertFalse(slow.late(nil).written)
    }

    func testRelatedNovelsKeepTheChaptersInPlace() throws {
        let copy = try decode(LinkedNovel.self, #"{"id":"n-2","source":"s","title":"T"}"#)
        let own = try decode(LinkedNovel.self, #"{"id":"n-1","source":"s","title":"T"}"#)
        let some = NovelShelves().heard(linked: [copy, own], related: nil, similar: [], of: "n-1")
        XCTAssertEqual(some.linked.map(\.id), ["n-2"], "never the novel itself")
        XCTAssertEqual(some.count, 1)
        XCTAssertEqual(some.heard(linked: nil, related: [], similar: nil, of: "n-1"), some, "a part not heard stays")
        XCTAssertEqual(NovelShelves.place(known: some), .top)
        XCTAssertEqual(NovelShelves.place(known: NovelShelves()), .foot, "none known: one that comes doesn't push the chapters")
        XCTAssertEqual(NovelShelves.place(known: nil), .foot)
        XCTAssertEqual(some.shown(after: NovelShelves(), at: .top), some, "a row isn't taken from over the chapters")
        XCTAssertTrue(some.shown(after: NovelShelves(), at: .foot).isEmpty)
    }

    func testContentNotesStandOnce() throws {
        let before = try decode(BookBefore.self, #"{"status":"ready","contentNotes":["Grief","a storm at sea"," "]}"#)
        XCTAssertEqual(BeforeLogic.notes(["grief"], before), ["grief", "a storm at sea"])
        XCTAssertEqual(BeforeLogic.notes(nil, before), ["Grief", "a storm at sea"])
        XCTAssertEqual(BeforeLogic.notes(["grief"], nil), ["grief"])
        XCTAssertEqual(BeforeLogic.notes(nil, try decode(BookBefore.self, #"{"status":"writing","contentNotes":["x"]}"#)), [])
    }

    func testTheVolumesBeforeAreOneList() throws {
        let before = try decode(BookBefore.self, """
        {"status":"none","seriesTitle":"The Lighthouse Years","seriesPosition":4,"earlier":[{"publicationId":"b-1","title":"One","position":1,"finished":true},
         {"publicationId":"b-2","title":"Two","position":2,"finished":false},{"publicationId":"b-3","title":"Three","position":3}]}
        """)
        let bare = try XCTUnwrap(SeriesLogic.joined(nil, before))
        XCTAssertEqual(SeriesLogic.state(bare), .listed)
        XCTAssertEqual(SeriesLogic.placement(bare), "Book 4 of The Lighthouse Years")
        XCTAssertEqual(SeriesLogic.covered(bare), "Books 1–3")
        XCTAssertFalse(SeriesLogic.shouldOffer(bare, neverRead: true, returning: false, previouslyHasContent: false), "nothing is told of them")
        let told = try decode(SeriesRecap.self, #"{"available":true,"items":[{"publicationId":"b-2","title":"Two","volume":2,"status":"ready","recap":"r"}]}"#)
        let both = try XCTUnwrap(SeriesLogic.joined(told, before))
        XCTAssertEqual(both.items?.map(\.publicationId), ["b-1", "b-2", "b-3"])
        XCTAssertEqual(both.items?.map(\.isReady), [false, true, false])
        XCTAssertEqual(both.items?.first?.coverage, "full")
        XCTAssertEqual(SeriesLogic.state(both), .ready)
        XCTAssertEqual(SeriesLogic.joined(told, nil), told)
        XCTAssertNil(SeriesLogic.joined(nil, nil))
        XCTAssertEqual(CatchUpLogic.parts(on: [.series, .previously, .lost], hasRecap: false, series: .listed, begun: false), [.earlier])
    }

    // MARK: What to Read Next

    func testOneSheetForWhatToReadNext() {
        XCTAssertEqual(NextReadLogic.content(compares: true, moods: true, mood: ""), .compared)
        XCTAssertEqual(NextReadLogic.content(compares: true, moods: true, mood: "Dark and tense"), .mood)
        XCTAssertEqual(NextReadLogic.content(compares: true, moods: false, mood: "Dark and tense"), .compared, "switched off, a mood kept is not used")
        XCTAssertEqual(NextReadLogic.content(compares: false, moods: true, mood: ""), .choose)
        XCTAssertNil(MoodLogic.own(MoodLogic.presets[0]))
        XCTAssertNil(MoodLogic.own(""))
        XCTAssertEqual(MoodLogic.own("Rainy"), "Rainy")
        let shelf = ["a", "b", "c"].map { BookRecommendation(publicationId: $0) }
        let compared = [BookBrief.Pick(publicationId: "b", title: "B", why: "w")]
        XCTAssertEqual(NextReadLogic.others(shelf, compared: compared).map(\.publicationId), ["a", "c"], "no book twice")
    }

    func testTheWordsSearchedCanBeAsked() {
        XCTAssertEqual(LibraryAskLogic.offer(" grief ", on: true), "grief")
        XCTAssertNil(LibraryAskLogic.offer("  ", on: true))
        XCTAssertNil(LibraryAskLogic.offer("grief", on: false))
        XCTAssertNil(LibraryAskLogic.offer(String(repeating: "x", count: 600), on: true))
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

    func testAnswersCarryWhenTheyWereGiven() throws {
        var state = PracticeState()
        state.merge(deck([card("a", due: -100)]), now: now)
        state.answer("a", .again, answerId: "1", now: now)
        state.answer("a", .good, answerId: "2", now: now.addingTimeInterval(700.25))
        XCTAssertEqual(state.unsent.map(\.id), ["1", "2"], "in the order given")
        XCTAssertEqual(state.unsent.map { PlaceLogic.date($0.at) }, [now, now.addingTimeInterval(700.25)])
        let old = try decode(PracticeState.Unsent.self, #"{"id":"1","wordId":"a","answer":"good"}"#)
        XCTAssertNil(old.at)
    }

    func testAnswersAreSentWithTheirTime() async throws {
        final class Seen: Transport, @unchecked Sendable {
            var body = Data()
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                body = request.httpBody ?? Data()
                return (Data(#"{"id":"a","word":"a","meaning":"m"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let seen = Seen()
        let api = APIClient(transport: seen, credentials: Credentials(baseURL: "https://example.org", apiKey: "k"))
        _ = try await api.answerWord(id: "a", answer: "good", answerId: "1", answeredAt: PlaceLogic.stamp(now))
        XCTAssertEqual(try decode([String: String].self, String(decoding: seen.body, as: UTF8.self)),
                       ["answer": "good", "answerId": "1", "answeredAt": PlaceLogic.stamp(now)])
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

    func testADescriptionIsNamedNotOpened() throws {
        let answer = try decode(LibraryAnswer.self, """
        {"id":"1","question":"q","status":"done","answer":"a [1] b [2]","createdAt":"2026-12-24T10:00:00Z","citations":[
          {"number":1,"publicationId":"b-1","bookTitle":"T","position":3,"sectionLabel":"Part 4","snippet":"s","locator":{"revisionId":"r","resourceId":"x","progression":0.1}},
          {"number":2,"publicationId":"b-2","bookTitle":"U","sectionLabel":"About the book","snippet":"s"}]}
        """)
        XCTAssertEqual(answer.citations?.map(\.opens), [true, false])
        XCTAssertEqual(LibraryAskLogic.visible([answer]) { _ in 2 }.count, 1, "one section back hides nothing")
        XCTAssertEqual(LibraryAskLogic.visible([answer]) { _ in 1 }.count, 0, "the book was started over")
        XCTAssertEqual(LibraryAskLogic.visible([answer]) { $0 == "b-1" ? .max : -1 }.count, 1, "a description gives nothing away")
    }

    func testLibraryErrorsSayWhatHappened() {
        XCTAssertTrue(LibraryAskLogic.message(for: .status(409)).contains("haven't read any"))
        XCTAssertTrue(LibraryAskLogic.message(for: .status(429)).contains("asked in a book included"))
        XCTAssertTrue(LibraryAskLogic.message(for: .status(403)).contains("turned off"))
    }

    // MARK: Live answers

    func testMessagesAndPushesAreRead() {
        func message(_ json: String) -> LiveEvent? { LiveEvent.message(Data(json.utf8)) }
        XCTAssertEqual(message(#"{"type":"ask_library","data":{"id":"a","status":"done","question":"q"}}"#),
                       LiveEvent(type: "ask_library", id: "a", publicationId: nil, status: "done"))
        XCTAssertNil(message(#"{"type":"log_history","data":[{"id":"a"}]}"#))
        XCTAssertNil(message(#"{"type":"jobs","data":{"items":[]}}"#))
        XCTAssertEqual(LiveEvent.push(["body": ["type": "lost", "id": "a", "publicationId": "b", "status": "failed"]]),
                       LiveEvent(type: "lost", id: "a", publicationId: "b", status: "failed"))
        XCTAssertNil(LiveEvent.push(["type": "ask_library", "id": "a", "publicationId": ""])?.publicationId)
        XCTAssertNil(LiveEvent.push(["body": ["type": "novelUpdate", "novelId": "n"]]))
    }

    /// Hands over what the test sends; ends when closed.
    private final class FakeSocket: LiveSocket, @unchecked Sendable {
        let stream: AsyncStream<Data>
        let feed: AsyncStream<Data>.Continuation
        private var iterator: AsyncStream<Data>.Iterator
        init() {
            (stream, feed) = AsyncStream.makeStream()
            iterator = stream.makeAsyncIterator()
        }
        func receive() async throws -> Data {
            guard let next = await iterator.next() else { throw URLError(.networkConnectionLost) }
            return next
        }
        func close() { feed.finish() }
        private var taken = false
        func used() -> Bool { defer { taken = true }; return taken }
    }

    private func took(_ work: () async -> Void) async -> TimeInterval {
        let start = Date()
        await work()
        return Date().timeIntervalSince(start)
    }

    func testAnAnswerEndsTheWait() async {
        let socket = FakeSocket()
        let live = LiveUpdates { socket }
        socket.feed.yield(Data(#"{"type":"log_history","data":[]}"#.utf8))
        Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            socket.feed.yield(Data(#"{"type":"lost","data":{"id":"a","status":"running"}}"#.utf8))
            socket.feed.yield(Data(#"{"type":"lost","data":{"id":"a","status":"done"}}"#.utf8))
        }
        let waited = await took { await live.wait(for: "a", polling: 5) }
        XCTAssertLessThan(waited, 3)
        XCTAssertGreaterThan(waited, 0.1, "news that it is under way isn't the answer")
        // One that settled between two waits isn't waited for.
        await live.received(LiveEvent(type: "lost", id: "b", publicationId: nil, status: "done"))
        let missed = await took { await live.wait(for: "b", polling: 5) }
        XCTAssertLessThan(missed, 1)
    }

    func testWithoutAConnectionItIsTimeToAsk() async {
        let none = await took { await LiveUpdates().wait(for: "a", polling: 0.2) }
        XCTAssertLessThan(none, 2)
        // A line that breaks wakes everyone, as what came meanwhile was missed.
        let socket = FakeSocket()
        let live = LiveUpdates { socket }
        socket.feed.yield(Data("{}".utf8))
        await live.wait(for: "a", polling: 0.3)
        let connected = await live.connected
        XCTAssertTrue(connected)
        Task { try? await Task.sleep(nanoseconds: 200_000_000); socket.feed.finish() }
        let broken = await took { await live.wait(for: "a", polling: 0.3, connected: 10) }
        XCTAssertLessThan(broken, 5)
    }

    func testAnotherServerStartsAfresh() async {
        let socket = FakeSocket()
        let live = LiveUpdates { socket.used() ? nil : socket }
        socket.feed.yield(Data("{}".utf8))
        await live.received(LiveEvent(type: "lost", id: "a", publicationId: nil, status: "done"))
        Task { try? await Task.sleep(nanoseconds: 200_000_000); await live.reset() }
        let waited = await took { await live.wait(for: "b", polling: 5) }
        XCTAssertLessThan(waited, 3, "whoever waits asks the new server")
        let connected = await live.connected
        XCTAssertFalse(connected)
        await live.reset()
        let old = await took { await live.wait(for: "a", polling: 0.4) }
        XCTAssertGreaterThan(old, 0.2, "news from the old server is forgotten")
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

    // MARK: Theory Prefill, Practice Place, Timeline Filtering & Folding

    func testTheoryPrefillAndDuplicateCheck() {
        let saved = [
            BookTheory(id: "t1", text: "The clerk hid the key", status: "saved"),
            BookTheory(id: "local-1", text: "The bells signal midnight", status: "saved"),
        ]
        XCTAssertEqual(TheoryLogic.prefill("  The clerk hid the key \n"), "The clerk hid the key")
        XCTAssertTrue(TheoryLogic.contains(" The clerk hid the key ", in: saved))
        XCTAssertTrue(TheoryLogic.contains("The bells signal midnight", in: saved))
        XCTAssertFalse(TheoryLogic.contains("Something new", in: saved))
        XCTAssertFalse(TheoryLogic.contains("   ", in: saved))
        XCTAssertEqual(TheoryLogic.prefill(String(repeating: "a", count: 1200)).count, TheoryLogic.maxLength)
    }

    func testPracticePlaceRequiresBookAndSection() {
        let known = PracticeCard(id: "c1", word: "lantern", publicationId: "b-1", bookTitle: "Book",
                                 resourceId: "res-2", progression: 0.4, meaning: "light")
        XCTAssertEqual(PracticeLogic.place(for: known), .init(publicationId: "b-1", resourceId: "res-2", progression: 0.4))

        let missingResource = PracticeCard(id: "c2", word: "lantern", publicationId: "b-1", bookTitle: "Book",
                                           resourceId: nil, progression: 0.4, meaning: "light")
        XCTAssertNil(PracticeLogic.place(for: missingResource))

        let missingBook = PracticeCard(id: "c3", word: "lantern", publicationId: " ", bookTitle: nil,
                                       resourceId: "res-2", progression: nil, meaning: "light")
        XCTAssertNil(PracticeLogic.place(for: missingBook))
    }

    func testTimelinePeopleFilterAndPeriodFolding() {
        let wren = PublicationWho.Item(name: "Wren Halloway", firstAppearance: .init(position: 0, label: nil), mentions: 5, kind: "person")
        let clerk = PublicationWho.Item(name: "Tomas", firstAppearance: .init(position: 1, label: nil), mentions: 2, kind: "person")
        let future = PublicationWho.Item(name: "Future Guest", firstAppearance: .init(position: 9, label: nil), mentions: 1, kind: "person")

        var events: [BookTimeline.Event] = []
        for i in 1...12 {
            let when = i <= 4 ? "Ten years ago" : i <= 8 ? "Last winter" : "This week"
            let text = i % 2 == 0 ? "Wren visits pier \(i)" : i == 3 ? "Tomas meets Future Guest" : "Rain over pier \(i)"
            events.append(BookTimeline.Event(id: "e\(i)", when: when, text: text, sure: i != 5, position: 0))
        }
        let timeline = BookTimeline(status: "timeline", events: events, here: .init(afterId: "e6", when: "Now", section: "Part 2"))

        let people = TimelineLogic.people(in: timeline, from: [future, clerk, wren], upto: 2)
        XCTAssertEqual(people.map(\.name), ["Wren Halloway", "Tomas"])

        let filtered = TimelineLogic.rows(timeline, person: clerk)
        XCTAssertEqual(filtered.compactMap { row -> String? in
            if case .event(let e) = row { return e.id }
            return nil
        }, ["e3"])
        XCTAssertTrue(filtered.contains { if case .here = $0 { return true }; return false })

        let shortRows = Array(TimelineLogic.rows(timeline).prefix(5))
        XCTAssertEqual(TimelineLogic.periods(shortRows), [], "short lists stay flat")

        let periods = TimelineLogic.periods(TimelineLogic.rows(timeline))
        XCTAssertEqual(periods.count, 3)
        XCTAssertEqual(periods.map(\.title), ["Ten years ago", "Last winter", "This week"])
        XCTAssertEqual(periods.filter(\.containsHere).count, 1)
        XCTAssertTrue(periods[1].containsHere)
    }
}
