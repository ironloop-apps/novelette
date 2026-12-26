import XCTest
@testable import Novelette

/// One Ask: the conversation and the questions asked one by one, together.
final class AskThreadTests: XCTestCase {
    private func question(_ id: String, _ at: String, cites: [Int?] = [], status: String = "done", _ text: String? = nil) -> BookAnswer {
        BookAnswer(id: id, question: text ?? id, status: status, answer: "a",
                   citations: cites.enumerated().map { BookAnswer.Citation(number: $0.offset + 1, position: $0.element) }, createdAt: "2026-12-\(at)T10:00:00Z")
    }
    private func turn(_ id: String, _ at: String) -> TalkTurn {
        TalkTurn(id: id, question: id, status: "done", createdAt: "2026-12-\(at)T10:00:00Z")
    }

    func testOldQuestionsStandAmongTheTurnsByDate() {
        let entries = AskThreadLogic.entries(turns: [turn("t1", "05"), turn("t2", "10")],
                                             questions: [question("q1", "01"), question("q2", "07"), question("q3", "20")])
        XCTAssertEqual(entries.map(\.id), ["question:q1", "turn:t1", "question:q2", "turn:t2", "question:q3"])
        XCTAssertEqual(entries[0].turn.question, "q1")
        XCTAssertNil(entries[0].turn.place)
        XCTAssertEqual(AskThreadLogic.entries(turns: [turn("t1", "05")], questions: []).map(\.id), ["turn:t1"])
        XCTAssertEqual(AskThreadLogic.entries(turns: [], questions: [question("q1", "01")]).count, 1)
        var undated = question("q0", "01")
        undated.createdAt = nil
        XCTAssertEqual(AskThreadLogic.entries(turns: [turn("t1", "05")], questions: [undated]).count, 2, "none is dropped")
        var lost = turn("t1", "05")
        lost.createdAt = nil
        XCTAssertEqual(AskThreadLogic.entries(turns: [lost], questions: [question("q1", "09")]).count, 2)
    }

    func testTheServersOrderOfTheTurnsStays() {
        let entries = AskThreadLogic.entries(turns: [turn("late", "10"), turn("early", "05")], questions: [question("q", "07")])
        XCTAssertEqual(entries.map(\.turn.id), ["q", "late", "early"])
    }

    func testAnAnswerFromFurtherOnIsHeldBack() {
        let all = [question("start", "01", cites: [0]), question("vague", "02"), question("late", "03", cites: [1, 6]), question("since", "04"), question("near", "05", cites: [3])]
        let now = AskThreadLogic.shown(all, position: 2, finished: false)
        XCTAssertEqual(now.questions.map(\.id), ["start", "since", "near"], "one section back hides nothing, and what names no passage goes with the last held one")
        XCTAssertEqual(now.held, 2)
        XCTAssertEqual(AskThreadLogic.shown(all, position: 5, finished: false).held, 0, "they come back with the place")
        XCTAssertEqual(AskThreadLogic.shown(all, position: 0, finished: true).questions.count, 5)
        let unknown = AskThreadLogic.shown(all, position: nil, finished: false)
        XCTAssertEqual(unknown.questions.map(\.id), [], "an unknown place shows no answer that names one")
        XCTAssertEqual(unknown.held, 5)
        XCTAssertEqual(AskThreadLogic.shown(all, position: .max, finished: false).held, 0, "read on another device only")
    }

    func testAQuestionStillBeingAnsweredShows() {
        let all = [question("waiting", "01", status: "queued"), question("late", "02", cites: [9])]
        XCTAssertEqual(AskThreadLogic.shown(all, position: 1, finished: false).questions.map(\.id), ["waiting"])
    }

    func testAFailedOneAskedAgainIsGone() {
        let all = [question("1", "01", status: "failed", "Who?"), question("2", "02", status: "failed", "Why?"), question("3", "03", "Who?")]
        let shown = AskThreadLogic.shown(all, position: 1, finished: false)
        XCTAssertEqual(shown.questions.map(\.id), ["2", "3"])
        XCTAssertEqual(shown.held, 0)
    }

    func testWhichWayAQuestionGoes() {
        XCTAssertEqual(AskThreadLogic.way(talks: true, asks: true, full: false), .conversation)
        XCTAssertEqual(AskThreadLogic.way(talks: true, asks: true, full: true), .single, "a full conversation still answers")
        XCTAssertEqual(AskThreadLogic.way(talks: false, asks: true, full: false), .single)
        XCTAssertEqual(AskThreadLogic.way(talks: true, asks: false, full: false), .conversation)
        XCTAssertNil(AskThreadLogic.way(talks: true, asks: false, full: true))
        XCTAssertNil(AskThreadLogic.way(talks: false, asks: false, full: false))
    }

    func testAQuestionWhileOneIsPendingGoesOnItsOwn() {
        XCTAssertEqual(AskThreadLogic.way(talks: true, asks: true, full: false, pending: true), .single)
        XCTAssertEqual(AskThreadLogic.way(talks: true, asks: true, full: false, pending: false), .conversation)
        XCTAssertEqual(AskThreadLogic.way(talks: true, asks: false, full: false, pending: true), .conversation, "no single path: it waits")
        XCTAssertEqual(AskThreadLogic.way(talks: false, asks: true, full: false, pending: true), .single)
        XCTAssertNil(AskThreadLogic.way(talks: true, asks: false, full: true, pending: true))
    }

    func testSelectableTextLeavesOutThePassageMarks() {
        let cite = BookAnswer.Citation(number: 1, position: 1)
        XCTAssertEqual(AskThreadLogic.selectable(answer: "She left [1]. Then he stayed [1], alone.", citations: [cite]), "She left. Then he stayed, alone.")
        XCTAssertEqual(AskThreadLogic.selectable(answer: "Plain words.", citations: []), "Plain words.")
        XCTAssertEqual(AskThreadLogic.selectable(answer: "", citations: []), "")
    }

    func testStartersNameThePeopleOfThisChapter() {
        XCTAssertEqual(AskThreadLogic.starters(people: ["Wren", "The clerk", "Maren"], finished: false).prefix(2),
                       ["What do I know about Wren so far?", "What is there between Wren and the clerk?"])
        XCTAssertEqual(AskThreadLogic.starters(people: ["Wren"], finished: false)[1], "What does Wren want?")
        XCTAssertEqual(AskThreadLogic.starters(people: ["Wren"], finished: true)[1], "How did Wren change?")
        for finished in [true, false] {
            let plain = AskThreadLogic.starters(people: [], finished: finished)
            XCTAssertEqual(plain.count, 3)
            XCTAssertFalse(plain.contains { $0.contains(" they ") || $0.contains(" she ") }, "nobody unnamed")
            XCTAssertTrue(AskThreadLogic.starters(people: [String(repeating: "x", count: 400)], finished: finished).allSatisfy { AskLogic.validate($0) != nil })
        }
    }

    func testOnlyPeopleOfThePageAndTheChapterAreNamed() {
        let items = [PublicationWho.Item(name: "Harbour Watch", kind: "group"), PublicationWho.Item(name: "Osric", kind: "person"),
                     PublicationWho.Item(name: "Wren", kind: "person"), PublicationWho.Item(name: "Maren"), PublicationWho.Item(name: "The Lantern", kind: "ship")]
        let here = PeopleHere(page: ["The Lantern", "Harbour Watch", "Wren"], chapter: ["Wren": 1, "Maren": 4, "The Lantern": 9])
        XCTAssertEqual(AskThreadLogic.chapterPeople(items, here: here), ["Wren", "Maren"])
        XCTAssertEqual(AskThreadLogic.chapterPeople(items, here: PeopleHere()), [])
    }

    func testAQuestionBroughtAlongLosesNothing() {
        var draft = AskDraft("Half a thought")
        draft.bring("Who is Maren?")
        XCTAssertEqual(draft.text, "Who is Maren?")
        draft.sent()
        XCTAssertEqual(draft, AskDraft("Half a thought"), "it comes back once the other is sent")
        draft.bring("Who is Maren?")
        draft.closed()
        XCTAssertEqual(draft.text, "Half a thought", "or once the sheet is closed without")
        draft.bring("Who is Maren?")
        draft.text = "Who is Maren to Wren?"
        draft.closed()
        XCTAssertEqual(draft.text, "Who is Maren to Wren?", "a changed one is the reader's own")
        draft.bring("Who is Osric?")
        draft.sent()
        XCTAssertEqual(draft.text, "Half a thought\nWho is Maren to Wren?")
        var plain = AskDraft("Mine")
        plain.closed()
        XCTAssertEqual(plain.text, "Mine")
        plain.text = ""
        plain.bring("Who?")
        plain.bring("Why?")
        plain.sent()
        XCTAssertEqual(plain.text, "", "one brought along and never touched is not kept")
    }

    func testADraftIsKeptAcrossLaunches() throws {
        var draft = AskDraft("Half")
        draft.bring("Who?")
        XCTAssertEqual(try JSONDecoder().decode(AskDraft.self, from: JSONEncoder().encode(draft)), draft)
    }

    func testDeletingSaysWhatStays() {
        XCTAssertFalse(AskThreadLogic.deleteLine(questions: false).contains("stay"))
        XCTAssertTrue(AskThreadLogic.deleteLine(questions: true).contains("one by one stay"))
        XCTAssertTrue(AskThreadLogic.promise(finished: false).contains("read so far"))
    }
}
