import XCTest
@testable import Novelette

final class BookWebGateTests: XCTestCase {
    func testLateReadyFromPreviousSectionOrRenderIsIgnored() {
        var gate = BookWebGate()
        gate.start(resource: "res-1", token: 1)
        gate.commit()
        XCTAssertTrue(gate.beginPlacing(fromReady: true, resource: "res-1", token: 1))
        gate.markLoaded()
        gate.markPlaced()

        // Navigate back to the previous section in the reused web view.
        gate.start(resource: "res-0", token: 2)
        // Before commit, nothing from the old section is accepted.
        XCTAssertFalse(gate.beginPlacing(fromReady: true, resource: "res-1", token: 1))
        gate.commit()

        // A late ready from the previous section or an earlier render is still ignored.
        XCTAssertFalse(gate.beginPlacing(fromReady: true, resource: "res-1", token: 2))
        XCTAssertFalse(gate.beginPlacing(fromReady: true, resource: "res-0", token: 1))

        // Only the matching ready starts placement, and only once for this round.
        XCTAssertTrue(gate.beginPlacing(fromReady: true, resource: "res-0", token: 2))
        XCTAssertFalse(gate.beginPlacing(fromReady: true, resource: "res-0", token: 2))
        XCTAssertFalse(gate.beginPlacing(fromReady: false, resource: nil, token: nil))
    }

    func testUnloadedPositionCannotOverwriteTargetPlace() {
        var gate = BookWebGate()
        gate.start(resource: "res-0", token: 3)
        gate.commit()
        XCTAssertTrue(gate.beginPlacing(fromReady: true, resource: "res-0", token: 3))

        // While awaiting settled(), loaded is false: a reflow report must not be accepted.
        XCTAssertFalse(gate.acceptsPosition(resource: "res-0", token: 3))
        XCTAssertFalse(gate.placed)

        gate.markLoaded()
        XCTAssertFalse(gate.acceptsPosition(resource: "res-1", token: 3))
        XCTAssertFalse(gate.acceptsPosition(resource: "res-0", token: 2))
        XCTAssertTrue(gate.acceptsPosition(resource: "res-0", token: 3))
    }

    func testInvalidateStopsPendingRound() {
        var gate = BookWebGate()
        gate.start(resource: "res-0", token: 1)
        gate.commit()
        let round = gate.round
        gate.invalidate()
        XCTAssertNotEqual(gate.round, round)
        XCTAssertFalse(gate.committed)
        XCTAssertFalse(gate.loaded)
        XCTAssertFalse(gate.placed)
    }

    func testDeferredPlacementRetriesOnceWindowAndSizeArrive() {
        var gate = BookWebGate()
        gate.start(resource: "res-0", token: 1)
        gate.commit()
        XCTAssertTrue(gate.beginPlacing(fromReady: true, resource: "res-0", token: 1))
        XCTAssertFalse(gate.beginRetryPlacement())

        gate.markNeedsRetry()
        XCTAssertTrue(gate.needsRetry)
        XCTAssertTrue(gate.beginRetryPlacement())
        XCTAssertFalse(gate.needsRetry)
        XCTAssertFalse(gate.beginRetryPlacement())

        // Starting a new round drops any pending retry from the old round.
        gate.markNeedsRetry()
        gate.start(resource: "res-1", token: 2)
        XCTAssertFalse(gate.needsRetry)
        XCTAssertFalse(gate.beginRetryPlacement())
    }

    func testPagesAreCountedOnlyWithTheScreensInsets() {
        // iPhone Air: laid out before its insets came, the page had 5 pages instead of 6.
        XCTAssertFalse(BookWebGate.knows([0, 0], top: 68, bottom: 34))
        XCTAssertFalse(BookWebGate.knows([68, 0], top: 68, bottom: 34))
        XCTAssertTrue(BookWebGate.knows([68, 34], top: 68, bottom: 34))
        XCTAssertTrue(BookWebGate.knows([67.67, 34], top: 68, bottom: 34))
        // A screen without any, and a page that can't answer, are not waited for.
        XCTAssertTrue(BookWebGate.knows([0, 0], top: 0, bottom: 0))
        XCTAssertTrue(BookWebGate.knows(nil, top: 68, bottom: 34))
    }
}
