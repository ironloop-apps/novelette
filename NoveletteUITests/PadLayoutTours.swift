import XCTest

/// iPad: every main screen upright and on its side, photographed, and measured: nothing in a phone's
/// column with the rest of the screen empty, and siblings that start at the same edge.
final class PadLayoutTours: ScreenshotTests {
    private let sides: [UIDeviceOrientation] = [.portrait, .landscapeLeft]
    /// The Library's margin, which every page keeps.
    private let margin: CGFloat = 20

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func needsPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPad's layout")
        executionTimeAllowance = 420
    }

    private var width: CGFloat { app.frame.width }

    /// Shows the screen on both sides; `look` measures it.
    private func bothSides(_ name: String, _ look: (_ onItsSide: Bool, _ named: String) -> Void) {
        for side in sides {
            XCUIDevice.shared.orientation = side
            sleep(2)
            let flat = side == .landscapeLeft
            snap("pad-\(name)-\(flat ? "l" : "p")")
            look(flat, "\(name), \(flat ? "on its side" : "upright")")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
    }

    /// Covers in columns: from the margin on, as many as fill the width, none smaller than a phone's.
    private func assertGrid(_ prefix: String, gap: CGFloat, _ named: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(self.first(prefix).waitForExistence(timeout: 5), named, file: file, line: line)
        let covers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
            .map(\.frame).filter { $0.width > 40 && $0.minY > 0 && $0.minY < app.frame.height }
        let xs = Set(covers.map { ($0.minX * 2).rounded() / 2 }).sorted()
        guard xs.count > 1, let first = xs.first, let cover = covers.first else { return XCTFail("\(named): no grid of \(prefix)", file: file, line: line) }
        XCTAssertEqual(first, margin, accuracy: 3, "\(named): the covers start at the Library's edge", file: file, line: line)
        XCTAssertGreaterThan(cover.width, 125, "\(named): covers large enough for an iPad", file: file, line: line)
        XCTAssertLessThan(cover.width, 260, "\(named): and not blown up", file: file, line: line)
        let columns = (width - margin * 2 + gap) / (xs[1] - first)
        XCTAssertEqual(columns, columns.rounded(), accuracy: 0.08, "\(named): the columns fill the width", file: file, line: line)
    }

    /// The top of a book's or a novel's page.
    private func assertPage(cover: String, title: String, read: String, text: String, _ flat: Bool, _ named: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        let art = wait(cover).frame, name = wait(title).frame, button = wait(read).frame, words = wait(text).frame
        XCTAssertEqual(art.minX, margin, accuracy: 3, "\(named): the cover starts at the Library's edge", file: file, line: line)
        XCTAssertGreaterThan(art.width, 200, "\(named): a cover for an iPad", file: file, line: line)
        XCTAssertGreaterThan(name.minX, art.maxX, "\(named): the title is beside it", file: file, line: line)
        XCTAssertGreaterThan(button.minX, art.maxX - 4, "\(named): so is the button", file: file, line: line)
        XCTAssertLessThan(button.maxY, art.maxY + 40, "\(named): not under it", file: file, line: line)
        if flat {
            XCTAssertGreaterThan(words.minX, width / 2, "\(named): the description has the other half", file: file, line: line)
            XCTAssertLessThan(words.minY, art.midY, "\(named): from the top", file: file, line: line)
        } else {
            XCTAssertEqual(words.minX, margin, accuracy: 3, "\(named): the description starts at the edge", file: file, line: line)
            XCTAssertGreaterThan(words.minY, art.maxY, "\(named): under the cover", file: file, line: line)
        }
        XCTAssertLessThan(words.width, 800, "\(named): its lines can still be read", file: file, line: line)
    }

    func testShelves() throws {
        try needsPad()
        launch(["-aiBooks"])
        wait("library.novel.n-ember", 15)
        bothSides("library-novels") { _, named in assertGrid("library.novel.", gap: 12, named) }
        app.segmentedControls.buttons["Books"].tap()
        wait("shelf.continue", 15)
        bothSides("library-books") { _, named in
            let cover = first("shelf.continue.").frame
            XCTAssertEqual(cover.minX, margin, accuracy: 3, named)
            XCTAssertGreaterThan(cover.width, 150, "\(named): the shelf's covers are as large as the grid's")
        }
        wait("shelf.discover.all", 10).tap()
        wait("discover.row.101", 10)
        bothSides("you-might-like") { _, named in
            let xs = Set(["101", "102", "103"].map { element("discover.row.\($0)") }.filter(\.exists).map { $0.frame.minX.rounded() })
            XCTAssertGreaterThan(xs.count, 1, "\(named): in columns, not one long list")
        }
    }

    func testBookPage() throws {
        try needsPad()
        launch(["-aiBooks"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        for book in ["b-1", "b-2"] {
            scrollTo("book.\(book)").tap()
            wait("bookdetail.title")
            sleep(2)
            bothSides("book-\(book)") { flat, named in
                if element("bookdetail.description").exists {
                    assertPage(cover: "bookdetail.cover", title: "bookdetail.title", read: "bookdetail.read", text: "bookdetail.description", flat, named)
                } else {
                    XCTAssertEqual(wait("bookdetail.cover").frame.minX, margin, accuracy: 3, named)
                    XCTAssertGreaterThan(wait("bookdetail.read").frame.minX, wait("bookdetail.cover").frame.maxX - 4, named)
                }
            }
            app.navigationBars.buttons.firstMatch.tap()
            wait("library.shelf", 5)
            sleep(1)
        }
    }

    func testNovelPage() throws {
        try needsPad()
        launch()
        openFirstNovel()
        sleep(2)
        bothSides("novel") { flat, named in
            assertPage(cover: "novel.cover", title: "novel.title", read: "novel.read", text: "novel.description", flat, named)
        }
        scrollTo("novel.related", up: true).tap()
        XCTAssertTrue(app.navigationBars["Related"].waitForExistence(timeout: 5))
        bothSides("related") { _, _ in }
    }

    /// With large text the description goes back under the cover, and the buttons keep their words.
    func testLargeText() throws {
        try needsPad()
        launch(["-aiBooks", "-readerTheme", "sepia", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.title")
        sleep(2)
        bothSides("book-large-text") { _, named in
            let cover = wait("bookdetail.cover").frame, read = wait("bookdetail.read").frame, go = wait("bookdetail.goto").frame
            XCTAssertGreaterThan(read.minX, cover.maxX - 4, named)
            XCTAssertLessThan(go.maxX, width, "\(named): both buttons are on the screen")
            XCTAssertFalse(read.intersects(go.insetBy(dx: 1, dy: 1)), named)
        }
    }

    func testOtherTabs() throws {
        try needsPad()
        launch()
        tab("Updates").tap()
        wait("updates.n-ember", 10)
        bothSides("updates") { _, named in assertRow("updates.", named) }
        tab("History").tap()
        wait("history.resume.n-ember", 10)
        bothSides("history") { _, named in
            XCTAssertGreaterThan(wait("history.resume.n-ember").frame.maxX, width - 60, "\(named): its rows go to the edge, as in Updates")
        }
        tab("Browse").tap()
        wait("browse.source.lanternhall", 10)
        bothSides("browse") { _, named in assertRow("browse.source.", named) }
        wait("browse.segment").buttons["For You"].tap()
        wait("feed.n-quill", 10)
        bothSides("for-you") { _, named in assertGrid("feed.", gap: 14, named) }
        tab("Settings").tap()
        wait("settings.connection", 10)
        bothSides("settings") { _, _ in }
    }

    private func assertRow(_ prefix: String, _ named: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = first(prefix).frame
        XCTAssertLessThan(row.minX, 60, "\(named): its rows start at the left", file: file, line: line)
        XCTAssertGreaterThan(row.maxX, width - 140, "\(named): and go to the right", file: file, line: line)
    }

    /// The reader: a page upright, two on its side.
    func testReaders() throws {
        try needsPad()
        launch(["-aiBooks"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        bothSides("reader-book") { _, _ in }
    }
}
