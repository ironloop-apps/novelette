import XCTest
@testable import Novelette

final class LineFillTests: XCTestCase {
    func testOnlyModestGapsAreWidened() throws {
        XCTAssertEqual(try XCTUnwrap(LineFill.extra(used: 279.75, available: 300, gaps: 5, fontSize: 20)), 4, accuracy: 0.001)
        XCTAssertNil(LineFill.extra(used: 200, available: 300, gaps: 4, fontSize: 20), "too loose: ragged")
        XCTAssertNil(LineFill.extra(used: 290, available: 300, gaps: 0, fontSize: 20), "one word")
        XCTAssertNil(LineFill.extra(used: 300, available: 300, gaps: 5, fontSize: 20), "full")
    }

    func testABookSaysItsLanguage() {
        XCTAssertEqual(HTMLLanguage.tag("de"), "de")
        XCTAssertEqual(HTMLLanguage.tag(" en_GB "), "en-GB")
        for odd in [nil, "", "und", "English", "en\" onload=\"x"] { XCTAssertEqual(HTMLLanguage.tag(odd), "en", odd ?? "none") }
    }
}
