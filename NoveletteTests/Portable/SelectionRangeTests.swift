import XCTest
@testable import Novelette

final class SelectionRangeTests: XCTestCase {
    func testEitherOrderAndHeldToTheRowsThereAre() {
        XCTAssertEqual(SelectionRange.clamped(2, 5, count: 10), 2...5)
        XCTAssertEqual(SelectionRange.clamped(5, 2, count: 10), 2...5)
        XCTAssertEqual(SelectionRange.clamped(8, 14, count: 10), 8...9, "the list got shorter")
        XCTAssertEqual(SelectionRange.clamped(12, 14, count: 10), 9...9)
        XCTAssertEqual(SelectionRange.clamped(-3, 1, count: 10), 0...1)
        XCTAssertNil(SelectionRange.clamped(0, 0, count: 0))
    }
}
