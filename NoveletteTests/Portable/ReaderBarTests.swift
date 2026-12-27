import XCTest
@testable import Novelette

final class ReaderBarTests: XCTestCase {
    func testChapterButtonsInWordsWhereThereIsRoom() {
        // A 13" iPad both ways up, with every tool a book can have.
        XCTAssertTrue(ReaderBar.fit(width: 1032, tools: 5).words)
        XCTAssertTrue(ReaderBar.fit(width: 1376, tools: 5).words)
        // An 11" one upright, an iPad mini, a narrow window: the arrows.
        for width in [834.0, 744, 640] { XCTAssertFalse(ReaderBar.fit(width: width, tools: 5).words, "\(width)") }
    }

    /// The words are as wide as the reader's text is large.
    func testLargeTextHasTheArrows() {
        XCTAssertFalse(ReaderBar.fit(width: 1032, tools: 5, text: 1.6).words)
        XCTAssertTrue(ReaderBar.fit(width: 1376, tools: 5, text: 1.6).words)
        XCTAssertFalse(ReaderBar.fit(width: 1376, tools: 5, text: 3).words)
        XCTAssertEqual(ReaderBar.fit(width: 1032, tools: 5, text: 0.8), ReaderBar.fit(width: 1032, tools: 5))
    }

    func testEverythingFits() {
        for width in stride(from: 600.0, through: 1400, by: 20) {
            for tools in 2...5 {
                let fit = ReaderBar.fit(width: width, tools: tools)
                let used = Double(tools) * 52 + 84 + (fit.words ? 310 : 104) + fit.readout
                XCTAssertLessThanOrEqual(used, width, "\(width), \(tools) tools")
                XCTAssertGreaterThanOrEqual(fit.readout, 120)
                XCTAssertLessThanOrEqual(fit.readout, 420, "still a short drag")
            }
        }
    }
}
