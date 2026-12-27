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
        let look = ChapterLook(home: "c3", label: "Ch. 3", inside: true)
        XCTAssertFalse(look.keeps("c3"), "the page found isn't where one reads")
        XCTAssertTrue(look.keeps("c4"))
        XCTAssertFalse(look.ends(arrivingAt: "c3"), "back in the chapter isn't back at the page")
    }

    func testALookAtAnotherChapterIsAsBefore() {
        let look = ChapterLook(home: "c3", label: "Ch. 3")
        XCTAssertTrue(look.keeps("c3"))
        XCTAssertTrue(look.keeps("c9"))
        XCTAssertTrue(look.ends(arrivingAt: "c3"))
        XCTAssertTrue(look.ends(readToEnd: true, forNext: true, back: false))
        XCTAssertFalse(look.ends(readToEnd: true, forNext: true, back: true))
        XCTAssertFalse(look.ends(readToEnd: false, forNext: true, back: false))
        XCTAssertFalse(look.ends(readToEnd: true, forNext: false, back: false))
    }

    // MARK: Read on after it

    /// One rule, for a page found in the chapter of the place and for a chapter further on.
    func testReadToTheEndAndOnIsReading() {
        for look in [ChapterLook(home: "c3", label: "Ch. 3", inside: true), ChapterLook(home: "c3", label: "Ch. 3")] {
            XCTAssertTrue(look.ends(readToEnd: true, forNext: true, back: false))
            XCTAssertFalse(look.ends(readToEnd: false, forNext: true, back: false), "on from the middle is looking further")
            XCTAssertFalse(look.ends(readToEnd: true, forNext: false, back: false), "elsewhere")
            XCTAssertFalse(look.ends(readToEnd: true, forNext: true, back: true), "back to the place")
        }
    }

    func testTheWayBackSaysWhichChapter() {
        XCTAssertEqual(ReadingOn.backTitle(chapter: "Ch. 3", onShow: false), "Back to Ch. 3")
        XCTAssertEqual(ReadingOn.backTitle(chapter: "Ch. 3", onShow: true), "Back to Your Page")
        XCTAssertEqual(ReadingOn.backTitle(chapter: nil, onShow: false), "Back to Your Page")
        XCTAssertEqual(ReadingOn.backTitle(chapter: "", onShow: false), "Back to Your Page")
    }
}
