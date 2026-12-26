import XCTest
@testable import Novelette

final class PageTurnTests: XCTestCase {
    func testAPageLetGoOfFallsBack() {
        XCTAssertFalse(PageTurn.commits(dx: -100, velocity: -50, width: 400, toLeft: true), "a quarter of the way")
        XCTAssertFalse(PageTurn.commits(dx: -300, velocity: 600, width: 400, toLeft: true), "thrown back")
        XCTAssertFalse(PageTurn.commits(dx: 300, velocity: 0, width: 400, toLeft: true), "dragged the other way in the end")
        XCTAssertFalse(PageTurn.commits(dx: 0, velocity: 0, width: 0, toLeft: true))
    }

    func testAFlickOrALongDragTurns() {
        XCTAssertTrue(PageTurn.commits(dx: -20, velocity: -900, width: 400, toLeft: true))
        XCTAssertTrue(PageTurn.commits(dx: -200, velocity: 0, width: 400, toLeft: true))
        XCTAssertTrue(PageTurn.commits(dx: 200, velocity: 0, width: 400, toLeft: false))
    }

    func testEveryTapDuringATurnIsAPage() {
        var waiting = PendingTurns()
        XCTAssertNil(waiting.next())
        for _ in 0..<4 { waiting.add(forward: true) }
        XCTAssertEqual((0..<5).map { _ in waiting.next() }, [true, true, true, true, nil])
        waiting.add(forward: true); waiting.add(forward: false)
        XCTAssertTrue(waiting.isEmpty, "a tap back takes back one forward")
        waiting.add(forward: false)
        XCTAssertEqual(waiting.next(), false)
        waiting.add(forward: true); waiting.clear()
        XCTAssertNil(waiting.next())
    }

    func testOnlyADragDownCloses() {
        XCTAssertTrue(PageClose.isDown(dx: 0, dy: 40), "slowly, as a finger does")
        XCTAssertTrue(PageClose.isDown(dx: 0, dy: 2500))
        XCTAssertTrue(PageClose.isDown(dx: -120, dy: 300), "the arc of a thumb")
        XCTAssertFalse(PageClose.isDown(dx: 300, dy: 300), "neither a turn nor a close")
        XCTAssertFalse(PageClose.isDown(dx: -500, dy: 200), "a page turn")
        XCTAssertFalse(PageClose.isDown(dx: 0, dy: -400), "upward")
        XCTAssertTrue(PageClose.isDown(dx: 0, dy: 0), "a pinch has no direction")
    }

    func testAPointerSelectsWordsAndClosesOnlyFromTheBar() {
        XCTAssertTrue(PageClose.begins(dx: 0, dy: 300, onBar: false, pointer: false, free: true), "a finger, from anywhere")
        XCTAssertFalse(PageClose.begins(dx: 0, dy: 300, onBar: false, pointer: false, free: false), "but not over words it holds")
        XCTAssertFalse(PageClose.begins(dx: 0, dy: 300, onBar: false, pointer: true, free: true), "it is selecting, whether or not that is known yet")
        XCTAssertTrue(PageClose.begins(dx: 0, dy: 300, onBar: true, pointer: true, free: false))
        XCTAssertFalse(PageClose.begins(dx: 300, dy: 0, onBar: true, pointer: false, free: true), "sideways never")
    }

    func testAPopoverClosesByALongDragOrAThrow() {
        XCTAssertTrue(PageClose.commits(dy: 120, velocity: 0))
        XCTAssertTrue(PageClose.commits(dy: 40, velocity: 900))
        XCTAssertFalse(PageClose.commits(dy: 40, velocity: 0), "a small tug")
        XCTAssertFalse(PageClose.commits(dy: 140, velocity: -300), "brought back up")
        XCTAssertFalse(PageClose.commits(dy: 5, velocity: 900), "a tap that slipped")
    }

    func testATurnUnderWayAsTheReaderClosesCounts() {
        let now = Date(timeIntervalSince1970: 1000)
        var open = TurnReports()
        XCTAssertTrue(open.counts(at: now), "an open reader's page, turned to or not")
        open.turned()
        open.closed(at: now)
        XCTAssertTrue(open.counts(at: now.addingTimeInterval(0.4)), "the page it settled on")
        XCTAssertFalse(open.counts(at: now.addingTimeInterval(0.5)), "once")

        var still = TurnReports()
        still.turned()
        XCTAssertTrue(still.counts(at: now), "told before the close")
        still.closed(at: now)
        XCTAssertFalse(still.counts(at: now.addingTimeInterval(0.1)), "nothing was turned: the page is being taken apart")

        var late = TurnReports()
        late.closed(at: now)
        late.turned()
        XCTAssertFalse(late.counts(at: now.addingTimeInterval(5)), "the book may be open again by then")
    }
}
