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

    /// A finger going from its touch to `dx`, `dy` in `time`, heard of as it happens or, `late`, all at once.
    private func finger(_ dx: Double, _ dy: Double, in time: Double, rested: Double = 0.05, late: Double = 0, begins: Bool = true) -> CloseDrag {
        var drag = CloseDrag(at: 100)
        for i in 1...20 {
            let part = Double(i) / 20, at = 100 + rested + part * time
            drag.moved(dx: dx * part, dy: dy * part, at: at, now: max(at, 100 + late)) { _, _ in begins }
        }
        return drag
    }

    func testADragTheSystemLeftClosesWhenLetGoOf() {
        XCTAssertTrue(finger(8, 500, in: 1.4).closes(at: 101.45), "slow and long")
        XCTAssertTrue(finger(8, 500, in: 1.4).closes(at: 103), "and held still at the end")
        XCTAssertTrue(finger(4, 60, in: 0.05).closes(at: 100.1), "short and quick")
        XCTAssertFalse(finger(0, 55, in: 0.2).closes(at: 100.7), "let go of early")
        XCTAssertFalse(finger(300, 200, in: 0.3).closes(at: 100.35), "off to the side")
        XCTAssertFalse(finger(0, 500, in: 1.4, begins: false).closes(at: 101.45))
        XCTAssertFalse(finger(0, 500, in: 1.4, rested: 0.6).closes(at: 102), "held first: words")
        var back = finger(0, 300, in: 0.5)
        for i in 1...5 { back.moved(dx: 0, dy: 300 - Double(i) * 10, at: 100.55 + Double(i) * 0.02, now: 100.6) { _, _ in true } }
        XCTAssertFalse(back.closes(at: 100.66), "brought back up")
        var taken = finger(8, 500, in: 1.4)
        taken.taken()
        XCTAssertFalse(taken.closes(at: 101.45), "the system's to close or spring back")
    }

    /// The app was busy as the finger set off and hears of everything a second later, in one go.
    func testADragOnABusyPageIsNoHold() {
        XCTAssertTrue(finger(8, 500, in: 1.4, late: 1.3).closes(at: 101.45))
        XCTAssertTrue(finger(8, 500, in: 0.3, late: 1).closes(at: 100.35), "lifted before anyone heard of it")
    }

    func testThePageFollowsOnlyWhereTheSystemLeftIt() {
        var drag = CloseDrag(at: 100)
        drag.moved(dx: 0, dy: 40, at: 100.1, now: 100.1) { _, _ in true }
        XCTAssertTrue(drag.counts)
        XCTAssertFalse(drag.follow(now: 100.12), "the system has a moment")
        XCTAssertTrue(drag.follow(now: 100.2))
        XCTAssertTrue(drag.follows)
        XCTAssertFalse(drag.follow(now: 100.3), "once")
        var left = CloseDrag(at: 100)
        left.moved(dx: 0, dy: 40, at: 100.1, now: 100.1) { _, _ in true }
        left.taken()
        XCTAssertFalse(left.follow(now: 101), "two never move it")
        var short = CloseDrag(at: 100)
        short.moved(dx: 0, dy: 12, at: 100.1, now: 100.1) { _, _ in true }
        XCTAssertFalse(short.follow(now: 101), "it hardly moved")
        var turn = CloseDrag(at: 100)
        turn.moved(dx: -60, dy: 20, at: 100.1, now: 100.1) { _, _ in true }
        turn.moved(dx: -60, dy: 300, at: 100.4, now: 100.4) { _, _ in true }
        XCTAssertFalse(turn.counts, "a page turn stays one, wherever it goes then")
    }

    func testThePulledPageStaysUnderTheFinger() {
        let size = (w: 1000.0, h: 1400.0)
        XCTAssertEqual(PagePull(dx: 30, dy: -20, atX: 300, atY: 400, width: size.w, height: size.h).scale, 1)
        XCTAssertEqual(PagePull(dx: 30, dy: -20, atX: 300, atY: 400, width: size.w, height: size.h).y, 0, "not upward")
        for (dx, dy) in [(0.0, 50.0), (40, 700), (-60, 1400)] {
            let pull = PagePull(dx: dx, dy: dy, atX: 300, atY: 400, width: size.w, height: size.h)
            XCTAssertEqual(size.w / 2 + pull.x + pull.scale * (300 - size.w / 2), 300 + dx, accuracy: 0.001)
            XCTAssertEqual(size.h / 2 + pull.y + pull.scale * (400 - size.h / 2), 400 + dy, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(pull.scale, 0.7)
        }
        XCTAssertLessThan(PagePull(dx: 500, dy: 1, atX: 500, atY: 700, width: size.w, height: size.h).x, 2, "no jump sideways")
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
