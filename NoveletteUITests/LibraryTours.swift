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
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex.map(\.frame)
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

    private func assertRoom(_ ids: [String], _ named: String, file: StaticString = #filePath, line: UInt = #line) {
        let frames = ids.map { wait($0, file: file, line: line).frame }
        for (id, frame) in zip(ids, frames) {
            XCTAssertGreaterThanOrEqual(frame.width.rounded(), 44, "\(named): \(id) is \(frame)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(frame.height.rounded(), 44, "\(named): \(id) is \(frame)", file: file, line: line)
        }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertGreaterThanOrEqual(right.minX - left.maxX, 7, "\(named): space between \(ids)", file: file, line: line)
        }
    }

    // MARK: Room for a finger

    func testRoomForAFinger() {
        launch()
        tab("Updates").tap()
        wait("updates.n-ember", 10)
        eachWay("updates") { named in assertRoom(["updates.read.n-ember"], named) }
        tab("History").tap()
        wait("history.resume.n-tide", 10)
        eachWay("history") { named in assertRoom(["history.expand.n-tide", "history.resume.n-tide"], named) }
        tab("Library").tap()
        openFirstNovel()
        wait("novel.library")
        eachWay("novel-buttons") { named in
            assertRoom(["novel.read", "novel.library"], named)
            XCTAssertEqual(element("novel.read").frame.height, element("novel.library").frame.height, accuracy: 3, "\(named): both as high")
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
