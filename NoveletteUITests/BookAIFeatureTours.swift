import XCTest

/// After the Last Page, What to Read Next, New Recommendations and the
/// Book AI switches. Runs on iPhone and iPad: the reader's bar and its sheets differ there.
final class BookAIFeatureTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func showBooksShelf() {
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
    }

    private func openBookPage(_ id: String = "b-1") {
        showBooksShelf()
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

    private func menuItem(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func text(containing words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// The sheet is the page's sepia as it opens, and on iPhone pulled to full height too.
    private func checkSepia(_ title: String, done: String) {
        let bar = app.navigationBars[title]
        let name = title.filter(\.isLetter)
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "\(title) opens")
        sleep(1)
        snap("five-sepia-\(name)-open")
        assertSepia(under: bar, "\(title) as it opens")
        if !pad {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.04)))
            sleep(2)
            XCTAssertLessThan(bar.frame.minY, app.frame.height * 0.2, "\(title) is at full height")
            snap("five-sepia-\(name)-full")
            assertSepia(under: bar, "\(title) at full height")
        }
        wait(done).tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "\(title) closes")
    }

    private func pageForward() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4)))
        usleep(900_000)
    }

    // MARK: Reader

    func testNewSheetsStaySepia() {
        launch(["-readerTheme", "sepia"])
        openBookPage()
        openReader()
        showBookControls()
        wait("book.catchup").tap()
        wait("previously.text", 10)
        checkSepia("Catch Up", done: "catchup.done")
        showBookControls()
        wait("book.close").tap()
        sleep(1)
        app.navigationBars.buttons.firstMatch.tap()
        openBookPage("b-2")
        XCTAssertTrue(wait("bookdetail.read").label.contains("Read Again"), "a finished book begins anew")
        wait("bookdetail.read").tap()
        waitForBookPage("Part 1")
        showBookControls()
        wait("book.more").tap()
        menuItem("After the Last Page").tap()
        wait("brief.part.0", 20)
        checkSepia("After the Last Page", done: "brief.done")
    }

    /// Nothing about the ending until the reader has turned past it; then it is offered, and an
    /// unfinished book has to be marked finished first.
    func testAfterTheLastPage() {
        launch(["-aiBooks"])
        openBookPage()
        XCTAssertFalse(element("bookdetail.afterword").exists, "not on the page of a book still being read")
        openReader()
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Find in Book").waitForExistence(timeout: 3))
        XCTAssertFalse(menuItem("After the Last Page").exists, "nor in its menu")
        tapAt(0.5, 0.8)
        sleep(1)
        showBookControls()
        wait("book.contents").tap()
        wait("contents.nav-2").tap()
        waitForBookPage("Part 3")
        for _ in 0..<25 where !element("afterword.offer").exists { pageForward() }
        XCTAssertTrue(wait("afterword.offer").exists, "turning past the last page offers it")
        XCTAssertFalse(element("afterword.read").exists, "nothing of the ending until the book is finished")
        XCTAssertTrue(element("endcard.next").exists || element("endcard.picks").exists, "the next book is one tap away, finished or not")
        sleep(1)
        snap("five-06-the-end")
        wait("end.finish").tap()
        XCTAssertTrue(element("brief.part.0").waitForExistence(timeout: 25), "one button finishes it and opens its last screen")
        sleep(1)
        snap("five-08-afterword")
    }

    func testAfterTheLastPageFromTheBooksPage() {
        launch()
        openBookPage("b-2")
        scrollTo("bookdetail.afterword").tap()
        XCTAssertTrue(element("brief.part.2").waitForExistence(timeout: 20))
        sleep(1)
        snap("five-09-afterword-from-page")
    }

    // MARK: The book's page

    /// Its ••• menu lists every action there is for the book, grouped as in Books, and the page
    /// has the three most used AI tools in one strip with My Theories.
    func testBookPageMenuHasEveryAction() {
        launch()
        openBookPage()
        XCTAssertTrue(wait("bookdetail.catchUp").exists, "Catch Up is on the page of a book begun")
        XCTAssertTrue(element("bookdetail.who").exists, "and People")
        XCTAssertTrue(element("bookdetail.ask").exists, "and Ask")
        XCTAssertTrue(element("bookdetail.theories").exists, "in one strip with My Theories")
        sleep(1)
        snap("five-27-book-page-tools")

        wait("bookdetail.more").tap()
        for (id, title) in [("book.read", "Continue Reading"), ("book.find", "Find in Book"), ("book.catchUp", "Catch Up"),
                            ("book.ask", "Ask"), ("book.theories", "My Theories"),
                            ("book.finish", "Mark as Finished"), ("book.startOver", "Start From Beginning")] {
            XCTAssertTrue(menuItem(id, title).waitForExistence(timeout: 3), "the menu has \(title)")
        }
        XCTAssertFalse(menuItem("book.afterword", "After the Last Page").exists, "nothing about the ending before it")
        sleep(1)
        snap("five-28-book-page-menu")

        // From the page, about the saved place, in the sheet the reader uses.
        menuItem("book.catchUp", "Catch Up").tap()
        XCTAssertTrue(wait("previously.text", 15).label.contains("cold city"), "the last chapters at once, up to the saved place")
        XCTAssertTrue(element("brief.part.0").waitForExistence(timeout: 25), "and the scene there once it is written")
        sleep(1)
        snap("five-29-book-page-catch-up")
        wait("catchup.done").tap()
        XCTAssertTrue(element("catchup.done").waitForNonExistence(timeout: 5))
    }

    /// People from the book's page go no further than the saved place.
    func testPeopleFromTheBookPage() {
        launch()
        openBookPage()
        wait("bookdetail.who").tap()
        XCTAssertTrue(wait("who.item.Wren Halloway", 15).exists, "People opens from the book's page")
        XCTAssertFalse(element("who.item.The lamplighters").exists, "a name first met in the section being read stays hidden")
        sleep(1)
        snap("five-30-book-page-who")
        wait("who.done").tap()
        XCTAssertTrue(element("who.list").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("bookdetail.title").exists, "back on the book's page")
    }

    // MARK: Shelf

    func testWhatToReadNext() {
        launch(["-aiBooks"])
        showBooksShelf()
        wait("shelf.tools.next", 10).tap()
        // The shelf's picks first: the comparison, a few seconds later, comes in under them.
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'next.shelf.'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5), "the library's picks are there at once")
        sleep(1)
        let place = first.frame
        sleep(6)
        XCTAssertEqual(first.frame, place, "the comparison doesn't move them")
        snap("five-09-next-from-library")
        app.swipeUp()
        XCTAssertTrue(wait("next.book.b-3", 20).label.contains("About 5 hours"), "each book has its reading time")
        XCTAssertTrue(element("next.verdict").exists)
        sleep(1)
        snap("five-10-next")
        wait("next.again").tap()
        XCTAssertTrue(wait("next.working").exists, "the old suggestions stay while new ones are made")
        XCTAssertTrue(element("next.book.b-3").exists)
        XCTAssertTrue(wait("next.book.b-5", 20).exists, "then other books come")
        XCTAssertFalse(element("next.book.b-3").exists)
        snap("five-11-next-again")
        element("next.book.b-5").tap()
        XCTAssertTrue(wait("bookdetail.title").label.contains("Quiet Hours"), "a suggestion opens its book")
    }

    func testNewPicks() {
        launch(["-aiBooks"])
        showBooksShelf()
        wait("shelf.discover.all", 10).tap()
        XCTAssertTrue(wait("discover.updated").label.contains("Updated"), "the page says how old the list is")
        sleep(1)
        snap("five-12-discover-updated")
        wait("discover.refresh").tap()
        XCTAssertTrue(wait("discover.working").exists)
        snap("five-13-discover-working")
        // It goes on without the page.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(wait("shelf.discover.104", 25).exists, "new books arrive on the shelf")
        XCTAssertFalse(element("shelf.discover.101").exists)
        sleep(1)
        snap("five-14-shelf-new")
        wait("shelf.discover.menu").tap()
        XCTAssertTrue(menuItem("New Picks").waitForExistence(timeout: 3), "the shelf's own menu has it too")
        snap("five-15-shelf-menu")
    }

    /// You Might Like by idea: near first, each idea under its name, the reasons in full; one turned
    /// down can be taken back.
    func testYouMightLikeByIdea() {
        launch(["-aiBooks", "-discoverLanes"])
        showBooksShelf()
        wait("shelf.discover.all", 10).tap()
        XCTAssertTrue(wait("discover.section.close").label.contains("Closest to What You Love"))
        XCTAssertTrue(wait("discover.row.201").label.contains("won't look at"), "the whole reason: \(element("discover.row.201").label)")
        sleep(1)
        snap("five-17-ideas")
        element("discover.row.201").tap()
        XCTAssertTrue(wait("getsheet.get").exists)
        XCTAssertTrue(scrollTo("getsheet.reason").label.hasSuffix("won't look at."), "and in the book's own page")
        snap("five-17b-ideas-book")
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.get").waitForNonExistence(timeout: 5))

        element("discover.row.204").press(forDuration: 1.2)
        let no = app.buttons["Not Interested"]
        XCTAssertTrue(no.waitForExistence(timeout: 3))
        no.tap()
        XCTAssertTrue(element("discover.row.204").waitForNonExistence(timeout: 4))
        wait("discover.undo").tap()
        XCTAssertTrue(wait("discover.row.204").exists, "taken back")

        XCTAssertTrue(scrollTo("discover.section.idea.work as a way of life").exists, "an idea has its own name")
        XCTAssertTrue(scrollTo("discover.section.new").label.contains("Somewhere New"))
        sleep(1)
        snap("five-18-ideas-further")
    }

    func testNewPicksFail() {
        launch(["-aiBooks", "-refreshState", "failed"])
        showBooksShelf()
        wait("shelf.discover.all", 10).tap()
        wait("discover.refresh").tap()
        XCTAssertTrue(wait("discover.refresh.error", 25).label.contains("unchanged"), "a failure is said plainly")
        XCTAssertTrue(element("discover.row.101").exists, "and the old list stays")
        snap("five-16-discover-failed")
    }

    // MARK: Switches

    private func flip(_ id: String, to on: Bool) {
        let row = scrollTo(id), want = on ? "1" : "0"
        // A tap can get lost on a busy simulator, with nothing on the screen moving: once more, as a person would.
        for _ in 0..<2 where (element(id).value as? String) != want {
            let inner = row.switches.firstMatch
            if inner.exists { inner.tap() } else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap() }
            let deadline = Date().addingTimeInterval(4)
            while (element(id).value as? String) != want, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        }
        XCTAssertEqual(element(id).value as? String, want, "\(id) is \(on ? "on" : "off")")
    }

    private func openSwitches() {
        tab("Settings").tap()
        let page = app.navigationBars["Book AI"]
        if !page.exists { scrollTo("settings.ai").tap() }
        XCTAssertTrue(page.waitForExistence(timeout: 5), "the Book AI settings open")
    }

    func testTurningToolsOffHidesThemEverywhere() {
        launch(["-aiBooks"])
        showBooksShelf()
        wait("shelf.next", 10)
        openSwitches()
        sleep(1)
        snap("five-17-book-ai-settings")
        for name in ["who", "lost", "ask"] { flip("ai.switch.\(name)", to: false) }
        XCTAssertFalse(scrollTo("ai.switch.connections", up: true).isEnabled, "the Cast Map goes with People")
        snap("five-18-settings-some-off")
        for name in ["nextRead", "recommendations", "tags"] { flip("ai.switch.\(name)", to: false) }
        snap("five-19-settings-choosing-off")

        tab("Library").tap()
        XCTAssertTrue(wait("shelf.tools.search").exists, "searching inside books isn't AI and stays")
        for gone in ["shelf.tools.next", "shelf.next", "shelf.discover"] {
            XCTAssertTrue(element(gone).waitForNonExistence(timeout: 4), "\(gone) is gone")
        }
        sleep(1)
        snap("five-20-shelf-tools-off")
        openBookPage()
        XCTAssertFalse(element("bookdetail.tags").exists, "no tags")
        openReader()
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Catch Up").waitForExistence(timeout: 3), "it still has the recaps, which are on")
        XCTAssertTrue(menuItem("Find in Book").exists)
        for gone in ["Ask", "People"] { XCTAssertFalse(menuItem(gone).exists, "\(gone) is gone from the menu") }
        snap("five-21-reader-menu-some-off")
        tapAt(0.5, 0.8)
        sleep(1)
        showBookControls()
        wait("book.close").tap()
        sleep(1)

        // The one switch for everything, and back: each tool's own choice is kept.
        openSwitches()
        scrollTo("ai.enabled", up: true)
        flip("ai.enabled", to: false)
        flip("ai.enabled", to: true)
        flip("ai.switch.recommendations", to: true)
        XCTAssertEqual(scrollTo("ai.switch.nextRead", up: true).value as? String, "0", "What to Read Next is still off")
        tab("Library").tap()
        if !element("shelf.tools.search").exists { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(wait("shelf.discover", 10).exists, "the recommendations are back at once")
        XCTAssertFalse(element("shelf.tools.next").exists)
        snap("five-22-back-on")
    }

    func testEverythingOffLeavesOnlyFind() {
        launch(["-aiGap"])
        openSwitches()
        flip("ai.enabled", to: false)
        snap("five-23-all-off")
        tab("Library").tap()
        openBookPage()
        XCTAssertFalse(element("bookdetail.tags").exists)
        openReader()
        sleep(3)
        XCTAssertFalse(element("previously.card").exists, "no card after a break")
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Find in Book").waitForExistence(timeout: 3), "Find in Book isn't AI")
        XCTAssertFalse(element("book.catchup").exists)
        for gone in ["Ask", "People", "Catch Up"] { XCTAssertFalse(menuItem(gone).exists, "\(gone) is gone") }
        snap("five-24-menu-only-find")

        // The end of the book is not AI: it can still be marked finished there.
        tapAt(0.5, 0.8)
        sleep(1)
        showBookControls()
        wait("book.contents").tap()
        wait("contents.nav-2").tap()
        waitForBookPage("Part 3")
        for _ in 0..<25 where !element("afterword.offer").exists { pageForward() }
        XCTAssertTrue(wait("end.finish").exists, "the end card is there with every AI tool off")
        XCTAssertFalse(element("afterword.read").exists, "without After the Last Page")
        snap("five-25-end-card-no-ai")
        element("end.finish").tap()
        XCTAssertTrue(wait("end.finished", 5).exists, "marked finished in place")
    }

    // MARK: Two devices and the keyboard

    /// Read on elsewhere, and the server is slow to say so: offered, never jumped to.
    func testAnotherDevicesPlaceIsOffered() {
        launch(["-otherDevice"])
        openBookPage()
        // Never opened here, so the first opening waits for the server's place.
        wait("bookdetail.read").tap()
        waitForBookPage("Part 3", timeout: 50)
        showBookControls()
        wait("book.contents").tap()
        wait("contents.nav-0").tap()
        waitForBookPage("Part 1")
        // A chapter picked in the contents is a look, until the reader says to read on there.
        wait("ask.stay", 10).tap()
        sleep(1) // the place is kept a moment after the page comes
        showBookControls()
        wait("book.close").tap()
        wait("bookdetail.read").tap()
        waitForBookPage("Part 1") // this device's place
        tapAt(0.92, 0.5)
        XCTAssertTrue(wait("otherdevice.card", 50).exists, "the other device's place is offered")
        XCTAssertFalse(app.webViews.descendants(matching: .any)["Part 3"].exists, "the page has not moved by itself")
        snap("five-26-other-device")
        pageForward()
        pageForward()
        XCTAssertTrue(element("otherdevice.go").exists, "still there after reading on")
        XCTAssertFalse(element("otherdevice.card").exists, "but out of the text's way")
        snap("five-26b-other-device-small")
        wait("otherdevice.go").tap()
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 3"].waitForExistence(timeout: 20))
        XCTAssertFalse(element("otherdevice.card").exists)
    }

    /// Read on elsewhere while the book stood open here: come back to it, the page goes there by itself,
    /// and the way back is there for a moment.
    func testComingBackGoesOnWhereItWasReadElsewhere() {
        launch(["-readElsewhere"])
        openBookPage()
        wait("bookdetail.read").tap()
        waitForBookPage("Part 2", timeout: 50)
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(5)
        app.activate()
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 3"].waitForExistence(timeout: 20), "no page was turned here: no question")
        XCTAssertFalse(element("otherdevice.card").exists)
        let back = wait("ask.back", 12)
        XCTAssertTrue(back.label.contains(pad ? "This iPad" : "This iPhone"), back.label)
        snap("five-27-read-elsewhere")
        back.tap()
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 20), "and back to where it was")
    }

    /// On iPad, which is where a keyboard is. Only page numbers are compared: the count can still
    /// follow the fonts by a page while the words on screen stay where they are.
    func testKeyboardInABook() throws {
        try XCTSkipUnless(pad, "keyboards are for the iPad")
        launch()
        openBookPage()
        openReader()
        func page() -> Int { element("book.page").label.split(separator: " ").compactMap { Int($0) }.first ?? 0 }
        let first = page()
        app.typeKey(.rightArrow, modifierFlags: [])
        sleep(2)
        let second = page()
        XCTAssertNotEqual(second, first, "the right arrow turns the page")
        app.typeKey(.leftArrow, modifierFlags: [])
        sleep(2)
        XCTAssertEqual(page(), first, "the left arrow turns back")
        app.typeKey(" ", modifierFlags: [])
        sleep(2)
        XCTAssertEqual(page(), second, "space turns the page")
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(wait("find.field", 5).exists, "Command-F opens Find in Book")
        dismissPopover()
        XCTAssertTrue(element("find.field").waitForNonExistence(timeout: 5))
        sleep(2)
        app.typeKey(.leftArrow, modifierFlags: [])
        sleep(2)
        XCTAssertEqual(page(), first, "the page has the keys again after a panel")
        app.typeKey("t", modifierFlags: .command)
        wait("contents.done", 6).tap()
        XCTAssertTrue(element("contents.done").waitForNonExistence(timeout: 5))
        sleep(1)
        app.typeKey("p", modifierFlags: [.command, .shift])
        wait("who.done", 10).tap()
        XCTAssertTrue(element("who.done").waitForNonExistence(timeout: 5))
        sleep(1)
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(wait("settings.mode", 6).exists, "Reading Settings open from their button")
        dismissPopover()
        XCTAssertTrue(element("settings.mode").waitForNonExistence(timeout: 5))
        sleep(2)
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(element("book.web").waitForNonExistence(timeout: 5), "Command-[ closes the book")
        sleep(2)
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(element("bookdetail.title").waitForNonExistence(timeout: 5), "and once more goes back to the Library")
        XCTAssertTrue(wait("library.shelf", 5).exists)
    }
}
