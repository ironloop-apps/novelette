import XCTest

/// The Library and the lists beside it: large text, room for a finger, what is on this device and what
/// is on its way to it. On an iPad each is looked at upright and on its side.
final class ListTours: ScreenshotTests {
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

    // MARK: What the app says

    /// In a bar over the tabs or the page's foot, not in an alert; every way the iPad is held.
    func testWhatIsSaidIsNoAlert() {
        launch()
        eachWay("library") { named in
            wait("library.novel.n-tide", 10).press(forDuration: 1.2)
            let check = menuItem(nil, "Check for New Chapters")
            XCTAssertTrue(check.waitForExistence(timeout: 4), named)
            check.tap()
            let said = wait("notice.text", 8)
            XCTAssertTrue(said.label.contains("Tidewright"), "\(named): \(said.label)")
            XCTAssertFalse(app.alerts.firstMatch.exists, named)
            usleep(500_000)
            let bar = said.frame
            snap("library-notice-\(Int(app.frame.width))")
            XCTAssertGreaterThan(bar.minY, app.frame.height / 2, "\(named): at the foot")
            XCTAssertLessThan(bar.maxY, app.frame.height - 8, named)
            XCTAssertEqual(bar.midX, app.frame.midX, accuracy: 30, "\(named): in the middle")
            if !pad { XCTAssertLessThan(bar.maxY, app.tabBars.firstMatch.frame.minY + 4, "over the tabs, not on them") }
            // Beside it everything can still be tapped.
            XCTAssertTrue(element("library.more").isHittable, named)
            XCTAssertTrue(said.waitForNonExistence(timeout: 10), "\(named): and it goes by itself")
        }
    }

    /// A read mark the server refuses while a chapter is open: said once it is closed.
    func testNothingIsSaidOverAReader() {
        launch(["-marksRefused"])
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3", timeout: 10)
        showControls()
        wait("reader.next").tap()
        waitForState(containing: "n-ember-c4", timeout: 10)
        sleep(4)
        XCTAssertFalse(element("notice.text").exists, "not over the page")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        snap("library-reader-undisturbed")
        showControls()
        wait("reader.close").tap()
        XCTAssertTrue(wait("notice.text", 10).label.contains("wasn't saved"), "but afterwards")
        snap("library-notice-after-reading")
    }

    // MARK: On this device

    private func downloadTen(of novel: String) {
        wait("library.novel.\(novel)", 10).press(forDuration: 1.2)
        let menu = menuItem(nil, "Download")
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        menu.tap()
        let ten = menuItem(nil, "Next 10 Chapters")
        XCTAssertTrue(ten.waitForExistence(timeout: 4))
        ten.tap()
    }

    /// The covers show what is on this device, and one filter leaves only those, on both shelves.
    func testDownloadedMarkAndFilter() {
        launch()
        downloadTen(of: "n-tide")
        let said = wait("notice.text", 8).label
        XCTAssertTrue(said.contains("Keep Novelette open until it's done"), said)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        let cover = element("library.novel.n-tide")
        let here = expectation(for: NSPredicate(format: "label CONTAINS 'downloaded'"), evaluatedWith: cover)
        XCTAssertEqual(XCTWaiter.wait(for: [here], timeout: 15), .completed, cover.label)
        XCTAssertFalse(element("library.novel.n-ember").label.contains("downloaded"))
        XCTAssertTrue(element("library.downloads").waitForNonExistence(timeout: 15), "nothing is on its way any more")
        eachWay("downloaded-mark") { named in XCTAssertTrue(cover.label.contains("downloaded"), named) }

        openLibraryMenu("library.filter", "Filter")
        let filter = menuItem("library.filter.downloaded", "Downloaded")
        XCTAssertTrue(filter.waitForExistence(timeout: 4))
        snap("library-filter-menu")
        filter.tap()
        sleep(1)
        closeMenu()
        XCTAssertTrue(element("library.novel.n-ember").waitForNonExistence(timeout: 5), "not on this device")
        XCTAssertTrue(cover.exists)
        eachWay("downloaded-only") { named in XCTAssertTrue(cover.exists, named) }
        openLibraryMore()
        app.buttons["Clear Filters"].tap()
        XCTAssertTrue(element("library.novel.n-ember").waitForExistence(timeout: 5))

        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1")
        openLibraryMenu("library.filter.downloaded", "Downloaded")
        sleep(1)
        closeMenu()
        XCTAssertTrue(app.staticTexts["No books are on this device."].waitForExistence(timeout: 5))
        snap("library-no-books-here")
        app.buttons["Clear Filters"].firstMatch.tap()
        XCTAssertTrue(element("book.b-1").waitForExistence(timeout: 5))
    }

    /// While something is on its way the Library says how far it is, and leads to Downloads.
    func testQueuePillAndKeptCount() {
        launch(["-slowChapters"])
        downloadTen(of: "n-tide")
        let pill = wait("library.downloads", 8)
        XCTAssertTrue(pill.label.contains("of 10"), pill.label)
        eachWay("queue-pill") { named in
            XCTAssertTrue(pill.exists && pill.isHittable, named)
            XCTAssertLessThan(pill.frame.maxX, app.frame.width - 8, named)
            XCTAssertFalse(pill.frame.intersects(element("library.category").frame), "\(named): beside the category, not on it")
        }
        app.segmentedControls.buttons["Books"].tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 5), "on both shelves")
        snap("library-queue-pill-books")
        app.segmentedControls.buttons["Novels"].tap()
        pill.tap()
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Keep Novelette open until it's done."].waitForExistence(timeout: 5))
        eachWay("downloads") { named in XCTAssertTrue(app.buttons["Cancel All"].exists, named) }
        app.buttons["Cancel All"].tap()
        scrollTo("downloads.keptCount")
        XCTAssertTrue(element("downloads.keptCount").label.contains("5") || app.staticTexts["5 Chapters"].exists || app.buttons["5 Chapters"].exists, "five, until chosen otherwise")
        element("downloads.keptCount").tap()
        let ten = menuItem(nil, "10 Chapters")
        XCTAssertTrue(ten.waitForExistence(timeout: 4))
        ten.tap()
        sleep(1)
        snap("library-kept-count")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(pill.waitForNonExistence(timeout: 5), "cancelled")
        wait("library.novel.n-ember").press(forDuration: 1.2)
        offers(["Keep Next 10 on This Device"], "Library")
    }

    // MARK: Menus and search

    private func offers(_ titles: [String], _ named: String, file: StaticString = #filePath, line: UInt = #line) {
        for title in titles {
            XCTAssertTrue(menuItem(nil, title).waitForExistence(timeout: 4), "\(named): \(title)", file: file, line: line)
        }
    }

    /// What a swipe does is in the long-press menu too.
    func testUpdatesMenu() {
        launch()
        tab("Updates").tap()
        let row = wait("updates.n-ember", 10)
        row.press(forDuration: 1.2)
        offers(["Continue Reading", "Open Novel", "Mark Read", "Download Next 10 Chapters"], "Updates")
        snap("library-updates-menu")
        menuItem(nil, "Mark Read").tap()
        XCTAssertTrue(wait("notice.text", 6).label.contains("marked read"))
        wait("notice.undo").tap()
        XCTAssertTrue(wait("updates.read.n-ember", 5).exists)
        row.press(forDuration: 1.2)
        offers(["Open Novel"], "Updates again")
        menuItem(nil, "Open Novel").tap()
        XCTAssertTrue(wait("novel.title", 8).exists)
    }

    func testHistoryMenuAndSearch() {
        launch(["-longHistory"])
        tab("History").tap()
        let row = wait("history.resume.n-tide", 10)
        app.staticTexts["Tidewright"].firstMatch.press(forDuration: 1.2)
        offers(["Continue Reading", "Open Novel", "Show Chapters", "Delete from History"], "History")
        snap("library-history-menu")
        menuItem(nil, "Show Chapters").tap()
        XCTAssertTrue(app.staticTexts["Chapter 2"].waitForExistence(timeout: 5))
        app.staticTexts["Tidewright"].firstMatch.press(forDuration: 1.2)
        offers(["Hide Chapters"], "opened")
        menuItem(nil, "Delete from History").tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "gone from the day")

        // One read long ago, on the third page of the server's list.
        openSearch().typeText("quill")
        XCTAssertTrue(wait("history.resume.n-quill", 10).exists)
        XCTAssertFalse(element("history.resume.n-ember").exists, "only what was looked for")
        eachWay("history-search") { named in XCTAssertTrue(element("history.resume.n-quill").exists, named) }
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText(" owl")
        XCTAssertTrue(element("history.resume.n-quill").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'No Results'")).firstMatch.waitForExistence(timeout: 5))
        snap("library-history-nothing")
    }

    // MARK: Large text

    /// The first on show: with large text the others are further down.
    private func firstNovel() -> XCUIElement {
        let novel = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'library.novel.'")).firstMatch
        XCTAssertTrue(novel.waitForExistence(timeout: 10), "the shelf is filled")
        return novel
    }

    func testCoversWithLargeText() {
        launch()
        wait("library.novel.n-ember", 10)
        let usual = element("library.novel.n-ember").frame.width
        app.terminate()
        launch(Self.largeText)
        XCTAssertGreaterThan(firstNovel().frame.width, usual * 1.2, "wider covers, with room for a title")
        eachWay("large-text-covers") { named in assertApart(frames("library.novel."), named) }
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1")
        eachWay("large-text-books") { named in assertApart(frames("book."), named) }
    }

    func testRowsWithLargeText() {
        launch(Self.largeText + ["-library.layout.list", "YES"])
        _ = firstNovel()
        eachWay("large-text-rows") { named in
            let rows = frames("library.novel.")
            XCTAssertGreaterThan(rows.first?.height ?? 0, 110, "\(named): a row is as high as its text")
            assertApart(rows, named)
            // No empty band under the shorter of them: a title of two lines, and one of one.
            let heights: [CGFloat] = rows.map { $0.height }
            if !pad { XCTAssertGreaterThan(heights.max() ?? 0, (heights.min() ?? 0) + 20, "\(named): each fits its own text") }
        }
    }
}
