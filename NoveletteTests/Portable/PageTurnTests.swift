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
}
