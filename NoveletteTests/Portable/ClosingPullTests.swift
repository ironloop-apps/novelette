import XCTest
@testable import Novelette

final class ClosingPullTests: XCTestCase {
    func testOnlyADragDownFromTheTopIsOne() {
        XCTAssertTrue(ClosingPull.begins(velocity: CGPoint(x: 40, y: 300), atTop: true))
        XCTAssertFalse(ClosingPull.begins(velocity: CGPoint(x: 40, y: 300), atTop: false), "further down it scrolls")
        XCTAssertFalse(ClosingPull.begins(velocity: CGPoint(x: 40, y: -300), atTop: true), "up scrolls")
        XCTAssertFalse(ClosingPull.begins(velocity: CGPoint(x: 400, y: 300), atTop: true), "sideways is something else")
        XCTAssertFalse(ClosingPull.begins(velocity: .zero, atTop: true))
    }

    func testFarOrFastCloses() {
        XCTAssertTrue(ClosingPull.closes(moved: 400, velocity: 0, height: 1180), "far, and let go at rest")
        XCTAssertTrue(ClosingPull.closes(moved: 60, velocity: 1500, height: 1180), "a flick")
        XCTAssertFalse(ClosingPull.closes(moved: 60, velocity: 100, height: 1180), "a nudge")
        XCTAssertFalse(ClosingPull.closes(moved: 10, velocity: 3000, height: 1180), "hardly moved")
        XCTAssertFalse(ClosingPull.closes(moved: 400, velocity: -600, height: 1180), "pushed back up")
        XCTAssertFalse(ClosingPull.closes(moved: 90, velocity: 0, height: 390), "a phone on its side still wants 100 points")
    }

    func testAFlickIsMeant() {
        XCTAssertTrue(ClosingPull.flicked(1500))
        XCTAssertFalse(ClosingPull.flicked(120), "partly taken back and let go")
    }

    func testTheTopOfAList() {
        XCTAssertTrue(ClosingPull.atTop(offset: -74, inset: 74))
        XCTAssertTrue(ClosingPull.atTop(offset: -73.5, inset: 74))
        XCTAssertTrue(ClosingPull.atTop(offset: -120, inset: 74))
        XCTAssertFalse(ClosingPull.atTop(offset: 0, inset: 74))
        XCTAssertTrue(ClosingPull.atTop(offset: 0, inset: 0))
    }
}
