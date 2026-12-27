import XCTest
@testable import Novelette

final class NoticesTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private func notice(_ text: String) -> ShownNotice { ShownNotice(text: text) }

    func testTheLatestIsShown() {
        var line = NoticeLine()
        line.say(notice("one"), quiet: false, at: start)
        XCTAssertEqual(line.shown?.text, "one")
        line.say(notice("two"), quiet: false, at: start + 2)
        XCTAssertEqual(line.shown?.text, "two")
        XCTAssertTrue(line.waiting.isEmpty, "the first has been read")
    }

    func testTwoThatComeTogetherAreBothSaid() {
        var line = NoticeLine()
        line.say(notice("one"), quiet: false, at: start)
        line.say(notice("two"), quiet: false, at: start + 0.1)
        XCTAssertEqual(line.shown?.text, "one")
        line.over(line.shown!.id, quiet: false, at: start + 3)
        XCTAssertEqual(line.shown?.text, "two")
        line.over(UUID(), quiet: false, at: start + 4)
        XCTAssertEqual(line.shown?.text, "two", "only its own end takes it away")
        line.over(line.shown!.id, quiet: false, at: start + 6)
        XCTAssertNil(line.shown)
    }

    func testNothingOverAnOpenBook() {
        var line = NoticeLine()
        line.say(notice("a mark wasn't saved"), quiet: true, at: start)
        XCTAssertNil(line.shown)
        for i in 1...4 { line.say(notice("\(i)"), quiet: true, at: start + Double(i)) }
        line.say(notice("3"), quiet: true, at: start + 9)
        XCTAssertEqual(line.waiting.map(\.text), ["2", "4", "3"], "the last ones, none of them twice")
        line.turned(quiet: false, at: start + 60)
        XCTAssertEqual(line.shown?.text, "2")
    }

    func testABookOpenedOverIt() {
        var line = NoticeLine()
        line.say(notice("one"), quiet: false, at: start)
        line.turned(quiet: true, at: start + 0.5)
        XCTAssertNil(line.shown)
        line.turned(quiet: false, at: start + 60)
        XCTAssertEqual(line.shown?.text, "one", "it was hardly seen")
        line.turned(quiet: true, at: start + 63)
        line.turned(quiet: false, at: start + 90)
        XCTAssertNil(line.shown, "now it was")
    }

    func testTimeToRead() {
        XCTAssertEqual(notice("Added").seconds, 3)
        XCTAssertEqual(notice("10 chapters are on their way. Keep Novelette open until it's done.").seconds, 5.1, accuracy: 0.01)
        XCTAssertEqual(notice(Array(repeating: "word", count: 60).joined(separator: " ")).seconds, 8)
        XCTAssertEqual(ShownNotice(text: "Marked read", undo: {}).seconds, 7)
    }
}
