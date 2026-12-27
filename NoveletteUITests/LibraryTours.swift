import XCTest

/// The Library and the lists beside it: large text, room for a finger, what is on this device and what
/// is on its way to it. On an iPad each is looked at upright and on its side.
final class LibraryTours: ScreenshotTests {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private static let largeText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]

    private func eachWay(_ name: String, _ look: (_ named: String) -> Void) {
        guard pad else {
            snap("library-\(name)")
            return look(name)
        }
        executionTimeAllowance = 420
        for side in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            snap("library-\(name)-\(side == .portrait ? "p" : "l")")
            look("\(name), \(side == .portrait ? "upright" : "on its side")")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
    }

    /// The covers or rows on the screen, whole ones only.
    private func frames(_ prefix: String) -> [CGRect] {
        app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex.map(\.frame)
            .filter { $0.minY > 0 && $0.maxY < app.frame.height }
    }

    private func assertApart(_ frames: [CGRect], _ named: String, file: StaticString = #filePath, line: UInt = #line) {
        for (i, one) in frames.enumerated() {
            XCTAssertLessThan(one.maxX, app.frame.width + 1, "\(named): it ends on the screen", file: file, line: line)
            for other in frames[(i + 1)...] {
                XCTAssertFalse(one.insetBy(dx: 1, dy: 1).intersects(other), "\(named): \(one) and \(other) lie over each other", file: file, line: line)
            }
        }
    }

    // MARK: Large text

    func testCoversWithLargeText() {
        launch()
        wait("library.novel.n-ember", 10)
        let usual = element("library.novel.n-ember").frame.width
        app.terminate()
        launch(Self.largeText)
        wait("library.novel.n-ember", 10)
        XCTAssertGreaterThan(element("library.novel.n-ember").frame.width, usual * 1.2, "wider covers, with room for a title")
        eachWay("large-text-covers") { named in assertApart(frames("library.novel."), named) }
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1")
        eachWay("large-text-books") { named in assertApart(frames("book."), named) }
    }

    func testRowsWithLargeText() {
        launch(Self.largeText + ["-library.layout.list", "YES"])
        wait("library.novel.n-ember", 10)
        eachWay("large-text-rows") { named in
            let rows = frames("library.novel.")
            XCTAssertGreaterThan(rows.first?.height ?? 0, 110, "\(named): a row is as high as its text")
            assertApart(rows, named)
        }
    }
}
