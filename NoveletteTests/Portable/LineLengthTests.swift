import XCTest
@testable import Novelette

final class LineLengthTests: XCTestCase {
    private let upright = CGSize(width: 1032, height: 1376), flat = CGSize(width: 1376, height: 1032)
    private typealias Shown = ReaderSettings.WidthControls

    func testUntilItIsTouchedNothingLooksDifferent() {
        var s = ReaderSettings()
        for size in stride(from: 13.0, through: 34, by: 0.5) {
            s.fontSize = size
            XCTAssertEqual(s.readableWidth, CGFloat(size) * 34)
        }
        s.fontSize = 19
        XCTAssertEqual(s.columnWidth(available: 988, size: upright), 646)
        XCTAssertEqual(s.columnWidth(available: 1332, size: flat), 646)
        XCTAssertEqual(s.columnWidth(available: 390, size: CGSize(width: 434, height: 900)), 390, "a narrow window")
        XCTAssertFalse(ReaderSettings().bookChange(to: s).text)
    }

    func testOneControlDecidesOnceItIsUsed() throws {
        var s = ReaderSettings()
        s.lineLength = 90
        XCTAssertEqual(s.columnWidth(available: 988, size: upright), 646 * 90 / 70, accuracy: 0.01)
        XCTAssertEqual(s.columnWidth(available: 1332, size: flat), 646 * 90 / 70, accuracy: 0.01, "on its side too, whatever its fraction was")
        s.lineLength = 160
        XCTAssertEqual(s.columnWidth(available: 988, size: upright), 988, "never past the margins")
        XCTAssertTrue(ReaderSettings().bookChange(to: s).text, "an open book is set anew")
        XCTAssertEqual(try JSONDecoder().decode(ReaderSettings.self, from: JSONEncoder().encode(s)), s)
        XCTAssertNil(try JSONDecoder().decode(ReaderSettings.self, from: Data("{}".utf8)).lineLength, "saved by an older version")
    }

    func testOnlyWhatDoesSomethingIsOffered() {
        var s = ReaderSettings()
        XCTAssertEqual(s.widthControls(on: [upright]), Shown(line: true))
        XCTAssertEqual(s.widthControls(on: [flat]), Shown(margins: true), "two pages: the margins set their width")
        XCTAssertEqual(s.widthControls(on: [upright, flat]), Shown(line: true, margins: true))
        s.mode = .scroll
        XCTAssertEqual(s.widthControls(on: [flat]), Shown(line: true))
        XCTAssertEqual(s.widthControls(on: [CGSize(width: 507, height: 1032)]), Shown(margins: true, portrait: true), "a narrow window has no line that long")
        s.fontSize = 34
        XCTAssertEqual(s.widthControls(on: [upright]), Shown(margins: true, portrait: true), "nor has large text")
        s.fontSize = 19; s.widthPortrait = 0.5
        XCTAssertEqual(s.widthControls(on: [upright]), Shown(margins: true, portrait: true), "chosen narrower than that before: as it was")
    }

    func testStepsGoFromAShortLineToTheFullWidth() {
        var s = ReaderSettings(), steps = 0
        XCTAssertEqual(s.lineLength(longer: true, on: [upright]), 75)
        XCTAssertEqual(s.lineLength(longer: false, on: [upright]), 65)
        while let next = s.lineLength(longer: true, on: [upright]) { s.lineLength = next; steps += 1; XCTAssertLessThan(steps, 50) }
        XCTAssertTrue(s.fillsTheWidth(on: [upright]))
        XCTAssertEqual(s.columnWidth(available: 988, size: upright), 988)
        XCTAssertEqual(s.widthControls(on: [upright]), Shown(line: true, margins: true), "from edge to edge the margins count again")
        while let next = s.lineLength(longer: false, on: [upright]) { s.lineLength = next }
        XCTAssertEqual(s.lineLength, 40)
    }
}
