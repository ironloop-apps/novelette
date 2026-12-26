import XCTest
@testable import Novelette

final class ChapterFindTests: XCTestCase {
    private let text = "The Lamp was lit. “Don’t,” she said. A lamplighter came; no lamp burned." as NSString

    private func found(_ query: String, _ words: ChapterFind.Words = .anywhere) -> [String] {
        ChapterFind.ranges(of: query, in: text, words: words).map { text.substring(with: $0) }
    }

    func testFindsWordsWhateverTheirCase() {
        XCTAssertEqual(found("lamp"), ["Lamp", "lamp", "lamp"])
        XCTAssertEqual(found("LAMP", .whole), ["Lamp", "lamp"], "lamplighter is another word")
        XCTAssertEqual(found("light", .starting), [])
        XCTAssertEqual(found("lamp", .starting).count, 3)
        XCTAssertEqual(found("  "), [])
        XCTAssertEqual(found("harbour"), [])
    }

    func testStraightQuotesFindCurlyOnes() {
        XCTAssertEqual(found("\"don't"), ["“Don’t"])
    }

    func testRangesAreTheTextsOwnPastAnEmoji() {
        let odd = "🙂🙂 the lamp" as NSString
        XCTAssertEqual(ChapterFind.ranges(of: "lamp", in: odd).map { odd.substring(with: $0) }, ["lamp"])
    }

    func testNotWithoutEnd() {
        let long = String(repeating: "a ", count: 5000) as NSString
        XCTAssertEqual(ChapterFind.ranges(of: "a", in: long).count, ChapterFind.most)
    }

    func testBeginsOnThePageAndGoesRound() {
        let found = [NSRange(location: 5, length: 4), NSRange(location: 50, length: 4), NSRange(location: 90, length: 4)]
        XCTAssertEqual(ChapterFind.start(at: 0, in: found), 0)
        XCTAssertEqual(ChapterFind.start(at: 40, in: found), 1)
        XCTAssertEqual(ChapterFind.start(at: 52, in: found), 1, "begun on the page before, it is still on this one")
        XCTAssertEqual(ChapterFind.start(at: 95, in: found), 0, "none further on: from the beginning")
        XCTAssertNil(ChapterFind.start(at: 0, in: []))
        XCTAssertEqual(ChapterFind.step(from: 2, forward: true, count: 3), 0)
        XCTAssertEqual(ChapterFind.step(from: 0, forward: false, count: 3), 2)
        XCTAssertEqual(ChapterFind.step(from: nil, forward: false, count: 3), 2)
        XCTAssertNil(ChapterFind.step(from: nil, forward: true, count: 0))
    }

    // MARK: The place stays

    func testALookInTheChapterDoesNotMoveThePlace() {
        let look = ChapterLook(home: "c3", label: "Your Page", inside: true)
        XCTAssertFalse(look.keeps("c3"), "the page found isn't where one reads")
        XCTAssertTrue(look.keeps("c4"))
        XCTAssertFalse(look.ends(leaving: "c3", readToEnd: true, forNext: true, back: false), "what lies between wasn't read")
        XCTAssertFalse(look.ends(arrivingAt: "c3"), "back in the chapter isn't back at the page")
        XCTAssertTrue(look.ends(leaving: "c4", readToEnd: true, forNext: true, back: false), "a chapter read through further on is")
    }

    func testALookAtAnotherChapterIsAsBefore() {
        let look = ChapterLook(home: "c3", label: "Ch. 3")
        XCTAssertTrue(look.keeps("c3"))
        XCTAssertTrue(look.keeps("c9"))
        XCTAssertTrue(look.ends(arrivingAt: "c3"))
        XCTAssertTrue(look.ends(leaving: "c9", readToEnd: true, forNext: true, back: false))
        XCTAssertFalse(look.ends(leaving: "c9", readToEnd: true, forNext: true, back: true))
        XCTAssertFalse(look.ends(leaving: "c9", readToEnd: false, forNext: true, back: false))
        XCTAssertFalse(look.ends(leaving: "c9", readToEnd: true, forNext: false, back: false))
    }
}
