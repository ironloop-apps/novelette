import XCTest

/// Drives every screen against the in-app sample server, asserts that each interaction
/// actually did something, and attaches a screenshot of each state for review.
final class ScreenshotTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ extra: [String] = []) {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments += ["-uiTesting"] + extra
        app.launch()
    }

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name + ".png"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    private func wait(_ id: String, _ timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let e = element(id)
        XCTAssertTrue(e.waitForExistence(timeout: timeout), "\(id) did not appear", file: file, line: line)
        return e
    }

    private var readerState: String { element("reader.state").label }

    private func waitForState(containing text: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if readerState.contains(text) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("reader state '\(readerState)' never contained '\(text)'", file: file, line: line)
    }

    private func tapAt(_ x: CGFloat, _ y: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    private func openFirstNovel() {
        wait("library.novel.n-ember").tap()
        wait("novel.title")
        XCTAssertTrue(app.staticTexts["The Ember Cartographer"].waitForExistence(timeout: 5))
    }

    // MARK: Tours

    func testLibraryTour() {
        launch()
        wait("library.novel.n-ember")
        sleep(1) // covers fade in
        snap("01-library")

        wait("library.category.Plan to read").tap()
        XCTAssertTrue(element("library.novel.n-lamp").waitForExistence(timeout: 3), "category filter should show its novels")
        XCTAssertFalse(element("library.novel.n-ember").exists, "category filter should hide other novels")
        snap("02-library-category")
        wait("library.category.All").tap()
        XCTAssertTrue(element("library.novel.n-ember").waitForExistence(timeout: 3))

        app.segmentedControls.buttons["Books"].tap()
        wait("book.b-1")
        sleep(1)
        snap("03-books")
        element("book.b-1").tap()
        XCTAssertTrue(app.webViews.staticTexts["Part 2"].waitForExistence(timeout: 8), "book content should render")
        sleep(2)
        snap("05-book-reader")
        wait("book.close").tap()
        wait("book.b-1")
        app.segmentedControls.buttons["Novels"].tap()

        element("library.novel.n-tide").press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Remove from Library"].waitForExistence(timeout: 3), "context menu should open")
        snap("04-library-context-menu")
        app.buttons["Check for Updates"].tap()
    }

    func testDetailAndPagedReader() {
        launch()
        openFirstNovel()
        sleep(1)
        snap("10-detail")
        app.swipeUp()
        snap("11-detail-chapters")
        app.swipeDown(); app.swipeDown()

        wait("novel.read").tap()
        wait("reader.state")
        waitForState(containing: "n-ember-c3 page")
        sleep(1)
        snap("12-reader-paged")

        let start = readerState
        tapAt(0.9, 0.5)
        waitForState(containing: "page 2 of")
        snap("13-reader-paged-tap-next")
        app.swipeLeft()
        waitForState(containing: "page 3 of")
        tapAt(0.1, 0.5)
        waitForState(containing: "page 2 of")
        XCTAssertNotEqual(start, readerState)

        tapAt(0.5, 0.5)
        wait("reader.close", 3)
        snap("14-reader-chrome")

        wait("reader.settings").tap()
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 3), "reader settings should open")
        snap("15-reader-settings")
        app.buttons["Sepia"].tap()
        app.swipeDown(velocity: .fast)
        sleep(1)
        snap("16-reader-sepia")

        // Chrome may have been hidden by the sheet; reveal it again.
        if !element("reader.chapters").exists { tapAt(0.5, 0.5) }
        wait("reader.chapters").tap()
        XCTAssertTrue(app.navigationBars["Chapters"].waitForExistence(timeout: 3))
        snap("17-reader-chapter-list")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Chapter 5")).firstMatch.tap()
        waitForState(containing: "n-ember-c5 page 1 of")
        snap("18-reader-jumped-chapter-5")

        // Paging back from the first page crosses into the previous chapter's last page.
        tapAt(0.1, 0.5)
        waitForState(containing: "n-ember-c4 page")
        let label = readerState
        if let r = label.range(of: "page "), let ofR = label.range(of: " of ") {
            XCTAssertEqual(String(label[r.upperBound..<ofR.lowerBound]), String(label[ofR.upperBound...]), "should land on the last page")
        }
        snap("19-reader-previous-chapter-end")

        tapAt(0.5, 0.5)
        wait("reader.close").tap()
        XCTAssertTrue(wait("novel.title").exists, "closing the reader returns to the novel")
    }

    func testScrollReaderDark() {
        launch(["-readerMode", "scroll", "-readerTheme", "dark"])
        openFirstNovel()
        wait("novel.read").tap()
        let text = wait("reader.scroll")
        sleep(1)
        snap("20-reader-scroll-dark")
        text.swipeUp()
        text.swipeUp()
        sleep(1)
        snap("21-reader-scroll-dark-scrolled")
        tapAt(0.5, 0.5)
        wait("reader.close", 3)
        XCTAssertNotEqual(element("reader.progress").label, "0%", "progress should move after scrolling")
        snap("22-reader-scroll-chrome")
        wait("reader.next").tap()
        XCTAssertTrue(app.staticTexts["Chapter 4"].waitForExistence(timeout: 5), "next chapter should load")
        sleep(1)
        snap("23-reader-scroll-next-chapter")
    }

    func testOtherTabs() {
        launch()
        app.tabBars.buttons["Updates"].tap()
        wait("updates.n-ember")
        sleep(1)
        snap("30-updates")

        app.tabBars.buttons["History"].tap()
        wait("history.resume.n-ember")
        sleep(1)
        snap("31-history")
        element("history.resume.n-ember").tap()
        wait("reader.state")
        tapAt(0.5, 0.5)
        wait("reader.close").tap()

        app.tabBars.buttons["Browse"].tap()
        wait("browse.source.lanternhall")
        snap("32-browse")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText("tide\n")
        XCTAssertTrue(element("result.n-tide").waitForExistence(timeout: 5), "search should find the novel")
        XCTAssertFalse(element("result.n-ember").exists, "search should filter")
        sleep(1)
        snap("33-search-results")
        // Clearing the query returns to the source list (the search bar has no Cancel on newer iOS).
        search.buttons.firstMatch.tap()

        wait("browse.source.lanternhall").tap()
        XCTAssertTrue(app.navigationBars["Lantern Hall"].waitForExistence(timeout: 5))
        sleep(1)
        snap("34-source-listing")

        app.tabBars.buttons["Settings"].tap()
        wait("settings.connection")
        snap("35-settings")
        wait("settings.reader").tap()
        snap("36-settings-reader")
        app.navigationBars.buttons.firstMatch.tap()
        wait("settings.connection").tap()
        wait("connection.url")
        snap("37-connection")
        wait("connection.save").tap()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 5), "connection test should succeed against the sample server")
    }

    func testUnconfiguredOnboarding() {
        launch(["-unconfigured"])
        let connect = wait("library.connect")
        snap("40-unconfigured")
        connect.tap()
        let url = wait("connection.url")
        url.tap()
        url.typeText("reader.example.invalid")
        let key = element("connection.key")
        key.tap()
        key.typeText("sample")
        wait("connection.save").tap()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 5))
        snap("41-connected")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element("library.novel.n-ember").waitForExistence(timeout: 8), "library loads after connecting")
    }
}
