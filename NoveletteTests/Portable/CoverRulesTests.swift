import XCTest
@testable import Novelette

final class CoverRulesTests: XCTestCase {
    func testColumnsAsBeforeAndFewerWithLargeText() {
        XCTAssertEqual(CoverRules.columns(width: 390, ideal: 120, large: false), 3)
        XCTAssertEqual(CoverRules.columns(width: 390, ideal: 120, large: true), 2)
        XCTAssertEqual(CoverRules.columns(width: 834, ideal: 150, large: false), 5)
        XCTAssertEqual(CoverRules.columns(width: 834, ideal: 150, large: true), 3)
        XCTAssertEqual(CoverRules.columns(width: 100, ideal: 180, large: true), 1)
    }

    func testARowIsItsCoverUntilItsTextNeedsMore() {
        XCTAssertEqual(CoverRules.rowHeight(title: 20.3, detail: 17.9, large: false), 96, "as it always was")
        XCTAssertEqual(CoverRules.rowHeight(title: 27.4, detail: 25.1, large: false), 96, "the largest ordinary size still fits")
        XCTAssertEqual(CoverRules.rowHeight(title: 33.4, detail: 29.8, large: true), 202)
    }

    func testNoLineBeginsWithTheDot() {
        XCTAssertEqual(CoverRules.detail("Lantern Hall · Completed", large: false), "Lantern Hall · Completed")
        XCTAssertEqual(CoverRules.detail("Lantern Hall · Completed", large: true), "Lantern Hall\nCompleted")
        XCTAssertNil(CoverRules.detail(nil, large: true))
    }

    func testBadges() {
        XCTAssertNil(CoverRules.badge(nil))
        XCTAssertNil(CoverRules.badge(0))
        XCTAssertEqual(CoverRules.badge(7), "7")
        XCTAssertEqual(CoverRules.badge(100), "99+")
        XCTAssertEqual(CoverRules.badgeSize(text: CGSize(width: 7.4, height: 14.3)), CGSize(width: 20, height: 20))
        XCTAssertEqual(CoverRules.badgeSize(text: CGSize(width: 15, height: 14.3)), CGSize(width: 27, height: 20))
        XCTAssertEqual(CoverRules.badgeSize(text: CGSize(width: 13, height: 26.3)), CGSize(width: 32, height: 32))
    }
}
