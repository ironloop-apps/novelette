import XCTest

/// How This World Works, Still Open in Catch Up, and the good places to stop, on iPhone and on iPad
/// upright and on its side.
final class NotebookTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func openBookPage(_ id: String = "b-1") {
        wait("library.shelf", 15)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.\(id)").tap()
        wait("bookdetail.title")
        sleep(1)
    }

    private func openReader() {
        wait("bookdetail.read").tap()
        waitForBookPage("Part 2")
    }

    private func showBookControls() {
        if !element("book.close").exists { tapAt(0.5, 0.3) }
        wait("book.close")
    }

    private func hideBookControls() {
        if element("book.close").exists { tapAt(0.5, 0.3) }
        XCTAssertTrue(element("book.close").waitForNonExistence(timeout: 6))
    }

    private func openWorld() {
        showBookControls()
        // The server's answer comes after the page.
        sleep(2)
        wait("book.more").tap()
        let item = menuItem("book.world", "How This World Works")
        XCTAssertTrue(item.waitForExistence(timeout: 8), "the menu has it beside the Timeline")
        item.tap()
        wait("world.list", 8)
        sleep(1)
    }

    /// As it stands, and on iPad on its side too.
    private func everySide(_ name: String, _ look: (_ named: String) -> Void = { _ in }) {
        for side in pad ? [UIDeviceOrientation.portrait, .landscapeLeft] : [.portrait] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            let named = name + (side == .portrait ? "" : "-l")
            snap(named)
            look(named)
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
    }

    // MARK: How this world works

    func testHowThisWorldWorks() {
        launch(["-notebook", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        let page = element("book.page").label
        openWorld()
        everySide("world-01-list") { named in
            let first = wait("world.entry.w1").frame, second = wait("world.entry.w2").frame
            if pad {
                XCTAssertEqual(first.minY, second.minY, accuracy: 3, "\(named): two beside each other")
                XCTAssertGreaterThan(second.minX, first.maxX, named)
                XCTAssertEqual(first.width, second.width, accuracy: 3, "\(named): each as wide")
            } else {
                XCTAssertGreaterThan(second.minY, first.maxY - 1, "\(named): one under the other")
            }
        }
        if let bar = Optional(app.navigationBars["How This World Works"]), bar.exists { assertSepia(under: bar, "How This World Works") }

        // What stood there before is folded away.
        XCTAssertFalse(element("world.w1.earlier.0").exists)
        scrollTo("world.w1.earlier").tap()
        XCTAssertTrue(wait("world.w1.earlier.0").exists)
        XCTAssertTrue(element("world.w1.earlier.1").exists, "all of it, the newest first")
        everySide("world-02-earlier")

        // One topic, then a search through all of them.
        wait("world.filter.place").tap()
        sleep(1)
        XCTAssertFalse(element("world.entry.w1").exists)
        XCTAssertTrue(element("world.entry.w4").exists)
        snap("world-03-places")
        openSearch("Search This World").tap()
        app.typeText("bells")
        sleep(1)
        XCTAssertTrue(element("world.entry.w6").exists)
        XCTAssertTrue(element("world.entry.w7").exists, "from another topic than the one picked")
        XCTAssertFalse(element("world.entry.w4").exists)
        snap("world-04-search")

        // The passage, with the way back to the page left.
        element("world.w6.told").tap()
        XCTAssertTrue(element("world.list").waitForNonExistence(timeout: 6))
        XCTAssertTrue(wait("ask.back", 25).exists, "a look, with the way back")
        waitForBookPage("Part 1")
        sleep(1)
        snap("world-05-passage")
        wait("ask.back").tap()
        waitForBookPage("Part 2")
        XCTAssertEqual(element("book.page").label, page, "back where reading was")
    }

    /// From the book's page, in the dark and with the largest text; dragged down it closes.
    func testTheWorldFromTheBooksPage() {
        launch(["-notebook", "-readerTheme", "dark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        openBookPage()
        sleep(2)
        wait("bookdetail.more").tap()
        let item = menuItem("book.world", "How This World Works")
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        item.tap()
        wait("world.list", 8)
        everySide("world-06-large-text") { named in
            let entry = wait("world.entry.w1").frame
            XCTAssertGreaterThan(entry.width, element("world.list").frame.width * 0.7, "\(named): one column, as wide as the sheet")
            XCTAssertLessThanOrEqual(entry.maxX, app.frame.maxX, named)
        }
        let bar = app.navigationBars["How This World Works"]
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.98)))
        XCTAssertTrue(element("world.list").waitForNonExistence(timeout: 5), "a drag down closes it")
    }

    /// Being written it says so quietly; of a book that explains nothing, or from an older server, not a word.
    func testTheWorldBeingWrittenAndNone() {
        launch(["-notebook", "-worldState", "writing"])
        openBookPage()
        openReader()
        openWorld()
        XCTAssertTrue(wait("world.writing").exists)
        everySide("world-07-writing")
        wait("world.done").tap()
        app.terminate()

        for arguments in [["-notebook", "-worldState", "none"], []] {
            launch(arguments)
            openBookPage()
            openReader()
            showBookControls()
            sleep(2)
            wait("book.more").tap()
            XCTAssertTrue(menuItem("book.timeline", "Timeline").waitForExistence(timeout: 8))
            XCTAssertFalse(menuItem("book.world", "How This World Works").exists, "\(arguments)")
            app.terminate()
        }
    }

    // MARK: Still open

    func testStillOpenInCatchUp() {
        launch(["-notebook", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        showBookControls()
        sleep(2)
        wait("book.catchup").tap()
        wait("catchup.list")
        scrollTo("question.q5")
        everySide("open-01-catch-up")
        XCTAssertTrue(scrollTo("questions.all").label.contains("4"), "all of them are a tap away")
        XCTAssertFalse(element("question.q2").exists, "Catch Up has the newest three")
        element("questions.all").tap()
        wait("questions.list")
        sleep(1)
        everySide("open-02-all")
        XCTAssertTrue(element("question.q2").exists)
        XCTAssertFalse(element("question.q1").exists, "the answered ones are folded away")
        scrollTo("questions.answered").tap()
        scrollTo("question.q1.answered")
        XCTAssertTrue(element("question.q1.raised").exists, "where it was asked and where it was answered")
        everySide("open-03-answered")
        scrollTo("question.q1.answered").tap()
        XCTAssertTrue(wait("ask.back", 25).exists, "a look, with the way back")
        waitForBookPage("Part 1")
        sleep(1)
        snap("open-04-passage")
    }

    func testStillOpenSwitchedOff() {
        launch(["-notebook", "-aiOff", "openQuestions,world"])
        openBookPage()
        openReader()
        showBookControls()
        sleep(2)
        wait("book.catchup").tap()
        wait("catchup.list")
        sleep(1)
        XCTAssertFalse(element("catchup.open").exists)
        for _ in 0..<4 { app.swipeUp() }
        XCTAssertFalse(element("catchup.open").exists)
    }

    // MARK: Good places to stop

    /// Pages from here to the stop named at the foot; 0 is this page.
    private func pagesToStop(_ label: String, _ what: String, unit: String = "page") -> Int? {
        if label.hasSuffix("Good stop on this \(unit)") { return 0 }
        guard let from = label.range(of: "Good stop in "), let n = Int(label[from.upperBound...].prefix { $0.isNumber }) else {
            XCTFail("\(what): \(label)")
            return nil
        }
        XCTAssertTrue(label.hasSuffix(n == 1 ? "1 \(unit)" : "\(n) \(unit)s"), "\(what), and nothing else is said of it: \(label)")
        return n
    }

    private func pageForward() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4)))
        sleep(2)
    }

    /// In the page's foot, one less with each page turned, counted anew in another size, and gone with its switch.
    func testGoodPlacesToStop() {
        for wide in pad ? [false, true] : [false] {
            XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
            launch(["-castDemo", "-notebook", "-aiOff", "timeline", "-readerTheme", wide ? "dark" : "sepia"])
            XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
            let named = wide ? "-l" : ""
            openBookPage()
            openReader()
            hideBookControls()
            let line = wait("book.stop", 25)
            XCTAssertTrue(element("book.pagesLeft").label.hasSuffix("in chapter"), "beside the pages left")
            XCTAssertGreaterThan(line.frame.minX, element("book.pagesLeft").frame.maxX - 1)
            XCTAssertGreaterThan(line.frame.minY, app.frame.height * 0.9, "in the margin under the text")
            snap("stop-01-foot\(named)")
            // Turned until a page without a stop on it, then one page nearer to it.
            var ahead = pagesToStop(line.label, "the foot")
            for _ in 0..<6 where ahead == 0 && element("book.stop").exists {
                pageForward()
                ahead = element("book.stop").exists ? pagesToStop(element("book.stop").label, "after a turn") : nil
            }
            if let before = ahead, before > 0 {
                pageForward()
                XCTAssertEqual(pagesToStop(wait("book.stop").label, "a page on"), before - 1, "one page nearer")
                snap("stop-02-nearer\(named)")
            }
            showBookControls()
            XCTAssertTrue(wait("book.progress").label.contains("Good stop"), "with the controls too: \(element("book.progress").label)")
            snap("stop-03-controls\(named)")

            wait("book.settings").tap()
            wait("settings.mode")
            for _ in 0..<3 { wait("settings.larger").tap() }
            closeReaderSettings()
            sleep(3)
            hideBookControls()
            if element("book.stop").waitForExistence(timeout: 6) { _ = pagesToStop(element("book.stop").label, "in a larger size") }
            snap("stop-04-larger\(named)")

            showBookControls()
            wait("book.settings").tap()
            wait("settings.mode")
            let row = scrollTo("settings.stops")
            snap("stop-05-switch\(named)")
            let inner = row.switches.firstMatch
            if inner.exists { inner.tap() } else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap() }
            sleep(1)
            closeReaderSettings()
            hideBookControls()
            XCTAssertTrue(wait("book.pagesLeft").exists)
            XCTAssertFalse(element("book.stop").exists, "switched off")
            app.terminate()
        }
    }

    /// Scrolled text has no margin for it: there it is with the controls, and nothing lies over the page.
    func testGoodPlacesToStopWhenScrolling() {
        launch(["-castDemo", "-notebook", "-aiOff", "timeline"])
        openBookPage()
        openReader()
        showBookControls()
        wait("book.settings").tap()
        wait("settings.mode")
        app.buttons["Scroll"].tap()
        sleep(1)
        closeReaderSettings()
        waitForBookPage()
        showBookControls()
        let said = expectation(for: NSPredicate(format: "label CONTAINS 'Good stop'"), evaluatedWith: element("book.progress"))
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 12), .completed, element("book.progress").label)
        _ = pagesToStop(element("book.progress").label, "scrolling", unit: "screen")
        snap("stop-06-scrolling")
        hideBookControls()
        XCTAssertFalse(element("book.stop").exists, "nothing over the text")
        snap("stop-07-scrolling-page")
    }
}
