import XCTest
@testable import Novelette
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class BookAskTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func testDecodesAskViewAndExplainView() throws {
        let ask = try decode(BookAnswer.self, """
        {
          "id": "ask-42",
          "publicationId": "b-1",
          "question": "Why does the clerk want the map?",
          "status": "done",
          "answer": "Because the cold city is not on any chart [1, 2].",
          "citations": [
            {
              "number": 1,
              "position": 0,
              "sectionLabel": "Part 1",
              "snippet": "The map was still warm when Wren unrolled it.",
              "locator": {
                "revisionId": "r1",
                "resourceId": "res-0",
                "href": "ch0.xhtml",
                "position": 0,
                "progression": 0.12,
                "totalProgression": 0.04,
                "before": "Counting-house table. ",
                "highlight": "The map was still warm",
                "after": " when Wren unrolled it."
              },
              "score": 0.94
            },
            {
              "number": 2,
              "position": 1,
              "snippet": "Not one that survived, anyway.",
              "locator": {
                "revisionId": "r1",
                "resourceId": "res-1",
                "position": 1,
                "progression": 0.45
              }
            }
          ],
          "model": "qwen3:30b-a3b-instruct-2507-q4_K_M",
          "createdAt": "2026-12-20T10:00:00.123456789Z",
          "answeredAt": "2026-12-20T10:03:12Z"
        }
        """)
        XCTAssertEqual(ask.id, "ask-42")
        XCTAssertEqual(ask.citations?.count, 2)
        XCTAssertEqual(ask.citations?[0].locator?.resourceId, "res-0")
        XCTAssertEqual(ask.citations?[0].locator?.progression, 0.12)
        XCTAssertNil(ask.citations?[1].sectionLabel)

        let minimalAsk = try decode(BookAnswer.self, """
        {"id":"ask-1","question":"Who?","status":"queued","createdAt":"2026-12-20T10:00:00Z"}
        """)
        XCTAssertNil(minimalAsk.answer)
        XCTAssertNil(minimalAsk.citations)

        let explain = try decode(BookExplanation.self, """
        {
          "id": "exp-7",
          "publicationId": "b-1",
          "position": 1,
          "selectedText": "The bells began their slow argument.",
          "status": "done",
          "explanation": "The town's clocks are unreliable.",
          "model": "qwen3:8b",
          "cached": true,
          "createdAt": "2026-12-20T11:00:00Z",
          "answeredAt": "2026-12-20T11:01:30Z"
        }
        """)
        XCTAssertEqual(explain.id, "exp-7")
        XCTAssertEqual(explain.cached, true)
        XCTAssertEqual(explain.explanation, "The town's clocks are unreliable.")
    }

    func testPendingStatuses() {
        XCTAssertTrue(AskLogic.isPending("queued"))
        XCTAssertTrue(AskLogic.isPending("running"))
        XCTAssertTrue(AskLogic.isPending("starting"))
        XCTAssertTrue(AskLogic.isPending(""))
        XCTAssertFalse(AskLogic.isPending("done"))
        XCTAssertFalse(AskLogic.isPending("failed"))
    }

    func testSortedOldestFirst() {
        let newest = BookAnswer(id: "3", question: "Newest", status: "done", createdAt: "2026-12-20T12:00:00.500Z")
        let middle = BookAnswer(id: "2", question: "Middle", status: "done", createdAt: "2026-12-20T11:00:00.123456789Z")
        let oldest = BookAnswer(id: "1", question: "Oldest", status: "done", createdAt: "2026-12-20T10:00:00Z")
        let undated = BookAnswer(id: "4", question: "Undated", status: "queued", createdAt: nil)
        XCTAssertEqual(AskLogic.sorted([newest, undated, oldest, middle]).map(\.id), ["1", "2", "3", "4"])
    }

    func testValidateQuestion() {
        XCTAssertNil(AskLogic.validate(""))
        XCTAssertNil(AskLogic.validate("   \n\t  "))
        XCTAssertEqual(AskLogic.validate("  Who is Wren? \n"), "Who is Wren?")
        let exact = String(repeating: "a", count: 500)
        XCTAssertEqual(AskLogic.validate(" \(exact) "), exact)
        let tooLong = String(repeating: "a", count: 501)
        XCTAssertNil(AskLogic.validate(tooLong))
    }

    func testClampSelection() {
        XCTAssertEqual(AskLogic.clampSelection("  hello world \n"), "hello world")
        let long = "  " + String(repeating: "x", count: 1600) + "  "
        let clamped = AskLogic.clampSelection(long)
        XCTAssertEqual(clamped.count, 1500)
        XCTAssertEqual(clamped, String(repeating: "x", count: 1500))
    }

    func testErrorMessages() {
        for code in [400, 404, 429, 501, 500] {
            XCTAssertFalse(AskLogic.errorMessage(status: code).isEmpty, "code \(code)")
        }
        XCTAssertTrue(AskLogic.errorMessage(status: 429).lowercased().contains("too many"))
        XCTAssertNotEqual(AskLogic.errorMessage(status: 400), AskLogic.errorMessage(status: 501))
    }

    func testSegments() {
        let citations = [
            BookAnswer.Citation(number: 1, position: 0, sectionLabel: "Part 1", snippet: "s1"),
            BookAnswer.Citation(number: 2, position: 1, sectionLabel: "Part 2", snippet: "s2"),
        ]

        XCTAssertEqual(
            AskLogic.segments(answer: "She drew the map [1].", citations: citations),
            [.text("She drew the map "), .citation(1), .text(".")]
        )
        XCTAssertEqual(
            AskLogic.segments(answer: "Both sources [1][2] agree.", citations: citations),
            [.text("Both sources "), .citation(1), .citation(2), .text(" agree.")]
        )
        XCTAssertEqual(
            AskLogic.segments(answer: "See [1, 2] and [1,2].", citations: citations),
            [.text("See "), .citation(1), .citation(2), .text(" and "), .citation(1), .citation(2), .text(".")]
        )
        XCTAssertEqual(
            AskLogic.segments(answer: "Unknown [3], partial [1, 9], [sic], and unclosed [1", citations: citations),
            [.text("Unknown [3], partial [1, 9], [sic], and unclosed [1")]
        )
        XCTAssertEqual(
            AskLogic.segments(answer: "Nested [[1]]", citations: citations),
            [.text("Nested ["), .citation(1), .text("]")]
        )
        XCTAssertEqual(AskLogic.segments(answer: "", citations: citations), [])
    }

    func testDraftWithPassageQuotesAndLeavesRoom() {
        XCTAssertEqual(AskLogic.draftWithPassage("   \n\t  "), "")
        let short = AskLogic.draftWithPassage("The lantern\n  went out.")
        XCTAssertEqual(short, "“The lantern went out.” ")

        let longWords = Array(repeating: "harbour", count: 80).joined(separator: " ")
        let drafted = AskLogic.draftWithPassage(longWords)
        XCTAssertTrue(drafted.hasPrefix("“"))
        XCTAssertTrue(drafted.hasSuffix("…” "))
        XCTAssertLessThanOrEqual(drafted.count + 140, AskLogic.maxQuestionLength, "leaves room for the user's question")
    }
}
