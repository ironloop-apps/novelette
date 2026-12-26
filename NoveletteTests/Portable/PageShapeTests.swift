import XCTest
@testable import Novelette

final class PageShapeTests: XCTestCase {
    private func beside(_ screen: Double, scale: Double = 1) -> Bool {
        PageShape.besides(width: screen - 40, scale: scale, hasText: true)
    }

    /// The iPads on their side have room for two halves, upright and beside another app none has.
    func testHalvesOnlyWhereThereIsRoom() {
        XCTAssertTrue(beside(1376), "13 inch on its side")
        XCTAssertTrue(beside(1210), "11 inch on its side")
        XCTAssertFalse(beside(1032), "13 inch upright")
        XCTAssertFalse(beside(834), "11 inch upright")
        XCTAssertFalse(beside(678), "half of the screen")
        XCTAssertFalse(beside(375), "Slide Over")
    }

    func testLargeTextNeedsMoreRoom() {
        XCTAssertTrue(beside(1376, scale: 1.2))
        XCTAssertFalse(beside(1376, scale: 1.8))
        XCTAssertTrue(beside(1210, scale: 0.8), "small text doesn't make a half narrower")
    }

    /// The large cover wherever a title and two buttons fit beside it, whatever the system calls the window.
    func testALargeCoverNeedsRoomForTheTitle() {
        func wide(_ width: Double, _ scale: Double = 1) -> Bool { PageRoom(width: width, scale: scale).wide }
        for width in [1376, 1210, 1032, 834, 678] { XCTAssertTrue(wide(Double(width)), "\(width)") }
        XCTAssertFalse(wide(561), "half of an 11 inch iPad")
        XCTAssertFalse(wide(375), "a third of the screen")
        XCTAssertFalse(wide(0), "iPhone")
        XCTAssertTrue(wide(1032, 1.94), "13 inch upright with large text")
        XCTAssertFalse(wide(678, 1.94), "half of the screen with large text")
        XCTAssertTrue(PageRoom(width: 1376, scale: 1).besides(hasText: true))
        XCTAssertFalse(PageRoom(width: 1032, scale: 1).besides(hasText: true))
        XCTAssertTrue(PageRoom.roomy(678)); XCTAssertFalse(PageRoom.roomy(438))
    }

    /// Nothing to read: no empty half.
    func testNoEmptyHalf() {
        XCTAssertFalse(PageShape.besides(width: 1336, scale: 1, hasText: false))
    }

    /// The map's sheet is a little narrower than the window (see MapSheetSize).
    func testTheMapKeepsRoomBesideItsCard() {
        func beside(_ window: Double) -> Bool { PageShape.cardBeside(width: min(window - 72, 1240), card: 332) }
        XCTAssertTrue(beside(1376)); XCTAssertTrue(beside(1210))
        XCTAssertTrue(beside(1032), "13 inch upright")
        XCTAssertFalse(beside(834), "11 inch upright: the map would be narrower than on its side")
        XCTAssertFalse(PageShape.cardBeside(width: 402, card: 332), "iPhone")
    }

    func testRunningText() {
        XCTAssertEqual(PageShape.text(width: 992, scale: 1), 760)
        XCTAssertEqual(PageShape.text(width: 600, scale: 1), 600)
        XCTAssertEqual(PageShape.text(width: 992, scale: 1.5), 992, "large text takes the width it needs")
    }
}
