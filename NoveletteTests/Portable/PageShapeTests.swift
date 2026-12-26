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

    /// Nothing to read: no empty half.
    func testNoEmptyHalf() {
        XCTAssertFalse(PageShape.besides(width: 1336, scale: 1, hasText: false))
    }

    func testRunningText() {
        XCTAssertEqual(PageShape.text(width: 992, scale: 1), 760)
        XCTAssertEqual(PageShape.text(width: 600, scale: 1), 600)
        XCTAssertEqual(PageShape.text(width: 992, scale: 1.5), 992, "large text takes the width it needs")
    }
}
