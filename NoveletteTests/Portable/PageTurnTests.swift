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

    private func begins(_ dx: Double = 0, _ dy: Double = 300, onBar: Bool = false, pointer: Bool = false,
                        under: PageClose.Under = .page, system: Bool = false, free: Bool = true) -> Bool {
        PageClose.begins(dx: dx, dy: dy, onBar: onBar, pointer: pointer, under: under, system: system, free: free)
    }

    func testAPointerSelectsWordsAndClosesOnlyFromTheBar() {
        XCTAssertTrue(begins(), "a finger, from anywhere")
        XCTAssertFalse(begins(free: false), "but not over words it holds")
        XCTAssertFalse(begins(pointer: true, system: true), "it is selecting, whether or not that is known yet")
        XCTAssertTrue(begins(onBar: true, pointer: true, free: false))
        XCTAssertFalse(begins(300, 0, onBar: true), "sideways never")
    }

    func testWhatLiesUnderTheFingerDecides() {
        XCTAssertTrue(begins(20, 350), "a page closes though the system would not, slowly and a little aslant")
        XCTAssertTrue(begins(40, 2500), "and quickly")
        XCTAssertFalse(begins(-700, 60, system: true), "a page turn")
        XCTAssertFalse(begins(under: .scrolledText, system: true), "text to scroll back goes first")
        XCTAssertTrue(begins(onBar: true, under: .scrolledText), "but not under the bar")
        XCTAssertFalse(begins(under: .other), "a card is dragged by itself")
        XCTAssertTrue(begins(under: .other, system: true))
        XCTAssertFalse(begins(0, 0), "a pinch is the system's to judge")
        XCTAssertTrue(begins(0, 0, system: true))
    }

    func testADragTheSystemLeftClosesWhenLetGoOf() {
        let drag = UntakenDrag(begins: true, rested: 0.05)
        XCTAssertTrue(drag.closes(dx: 8, dy: 500, velocity: 350), "slow and long")
        XCTAssertTrue(drag.closes(dx: 8, dy: 500, velocity: 0), "and held still at the end")
        XCTAssertTrue(drag.closes(dx: 4, dy: 60, velocity: 1500), "short and quick")
        XCTAssertFalse(drag.closes(dx: 0, dy: 55, velocity: 0), "let go of early")
        XCTAssertFalse(drag.closes(dx: 0, dy: 300, velocity: -400), "brought back up")
        XCTAssertFalse(drag.closes(dx: 300, dy: 200, velocity: 700), "off to the side")
        XCTAssertFalse(UntakenDrag(begins: false, rested: 0).closes(dx: 0, dy: 500, velocity: 350))
        XCTAssertFalse(UntakenDrag(begins: true, rested: 0.6).closes(dx: 0, dy: 500, velocity: 350), "held first: words")
        var taken = drag
        taken.taken()
        XCTAssertFalse(taken.closes(dx: 8, dy: 500, velocity: 350), "the system's to close or spring back")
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
