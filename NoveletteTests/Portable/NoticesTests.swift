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
        let undone = ShownNotice(text: "Marked read", undo: {})
        XCTAssertEqual(undone.seconds, 7)
        XCTAssertEqual(undone.seconds(assisted: false), 7)
        XCTAssertEqual(undone.seconds(assisted: true), 30, "to get to the button")
        XCTAssertEqual(notice("Added").seconds(assisted: true), 3, "nothing to get to")
    }

    func testNoUndoAfterReading() {
        var line = NoticeLine()
        line.say(ShownNotice(text: "one", undo: {}), quiet: false, at: start)
        line.say(ShownNotice(text: "two", undo: {}), quiet: false, at: start + 0.1)
        XCTAssertNotNil(line.shown?.undo)
        line.turned(quiet: true, at: start + 0.5)
        line.turned(quiet: false, at: start + 600)
        XCTAssertEqual(line.shown?.text, "one")
        XCTAssertNil(line.shown?.undo, "the marks may be others by now")
        line.over(line.shown!.id, quiet: false, at: start + 605)
        XCTAssertEqual(line.shown?.text, "two")
        XCTAssertNil(line.shown?.undo)
    }

    func testAboveTheKeyboard() {
        let window = CGRect(x: 0, y: 0, width: 400, height: 800)
        func lift(_ keyboard: CGRect) -> CGFloat { NoticePlace.lift(keyboard: keyboard, window: window, inset: 34) }
        XCTAssertEqual(lift(CGRect(x: 0, y: 500, width: 400, height: 300)), 266)
        XCTAssertEqual(lift(CGRect(x: 0, y: 800, width: 400, height: 300)), 0, "put away")
        XCTAssertEqual(lift(.zero), 0)
        XCTAssertEqual(lift(CGRect(x: 40, y: 300, width: 320, height: 250)), 0, "floating")
        XCTAssertEqual(lift(CGRect(x: 0, y: 780, width: 400, height: 20)), 0, "no higher than the safe area")
    }
}
