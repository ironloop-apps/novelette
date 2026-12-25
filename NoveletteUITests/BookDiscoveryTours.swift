import XCTest

/// UI tours for Find in Book, Search Inside Books, Character Connections in Who's Who,
/// the Books shelf discovery tools row, Pick by Mood, and Year in Books.
final class BookDiscoveryTours: ScreenshotTests {
    private func showBooksShelf() {
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
    }

    private func openBook(_ id: String) {
        showBooksShelf()
        scrollTo("book.\(id)").tap()
        wait("bookdetail.title")
        sleep(1)
    }

    private func openReader() {
        wait("bookdetail.read").tap()
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 40), "book content should render")
        wait("book.page")
    }

    private func showBookControls() {
        if !element("book.close").exists { tapAt(0.5, 0.3) }
        wait("book.close")
    }

    private func openAIMenuEntry(_ id: String?, _ title: String) {
        showBookControls()
        wait("book.more").tap()
        let entry = menuItem(id, title)
        XCTAssertTrue(entry.waitForExistence(timeout: 3), "\(title) appears in the AI menu")
        XCTAssertTrue(entry.isEnabled)
        entry.tap()
    }

    private func anyText(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    // MARK: - Find in Book

    func testFindInBookDefaultAndJump() {
        launch()
        openBook("b-1")
        openReader()
        openAIMenuEntry("book.find", "Find in Book")

        let field = wait("find.field")
        XCTAssertTrue(anyText(containing: "Only searches what you've read").exists)
        snap("find-01-empty")

        field.tap()
        field.typeText("warm map\n")
        let firstResult = wait("find.result.0", 10)
        XCTAssertTrue(firstResult.exists)
        snap("find-02-results")

        firstResult.tap()
        XCTAssertTrue(wait("ask.back", 15).exists, "Back to Your Page appears after jumping from Find")
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 1"].waitForExistence(timeout: 20))
        snap("find-03-jumped")

        // Reopening Find in Book keeps the last query and results while the book stays open.
        openAIMenuEntry("book.find", "Find in Book")
        XCTAssertTrue(wait("find.result.0", 5).exists, "previous results remain while the book is open")
        snap("find-04-kept-open")
        wait("find.done").tap()

        // Looking something up never moves the saved place, however far the reader pages about.
        sleep(1)
        if element("book.close").exists { tapAt(0.5, 0.3); sleep(1) }
        // On and back, so a short section never runs on into the reader's own page.
        for _ in 0..<3 { tapAt(0.92, 0.5); usleep(900_000); tapAt(0.5, 0.75); usleep(900_000) }
        XCTAssertTrue(wait("ask.back").exists, "the way back stays after six turns")
        XCTAssertTrue(element("ask.stay").exists)
        showBookControls()
        wait("book.close").tap()
        openReader()
        XCTAssertTrue(element("ask.back").waitForNonExistence(timeout: 2), "reopened at the reader's own page (Part 2)")
    }

    func testFindInBookStates() {
        launch(["-findState", "building"])
        openBook("b-1")
        openReader()
        openAIMenuEntry("book.find", "Find in Book")
        let buildingField = wait("find.field")
        buildingField.tap()
        buildingField.typeText("map\n")
        XCTAssertTrue(wait("find.result.0", 10).exists)
        XCTAssertTrue(anyText(containing: "Still preparing this book").exists)
        snap("find-05-building")
        app.terminate()

        launch(["-findState", "none"])
        openBook("b-1")
        openReader()
        openAIMenuEntry("book.find", "Find in Book")
        let noneField = wait("find.field")
        noneField.tap()
        noneField.typeText("nothing\n")
        XCTAssertTrue(wait("find.none", 10).exists)
        snap("find-06-none")
        app.terminate()

        launch(["-findState", "offline"])
        openBook("b-1")
        openReader()
        openAIMenuEntry("book.find", "Find in Book")
        let offlineField = wait("find.field")
        offlineField.tap()
        offlineField.typeText("map\n")
        XCTAssertTrue(anyText(containing: "Can't connect").waitForExistence(timeout: 10))
        XCTAssertTrue(anyText(containing: "isn't downloaded").exists, "and why this device can't search it either")
        snap("find-07-offline")
        app.terminate()

        // Downloaded, it is searched here, as far as it has been read.
        launch(["-findState", "offline"])
        openBook("b-1")
        wait("bookdetail.more").tap()
        menuItem("book.download", "Download for Offline").tap()
        XCTAssertTrue(wait("bookdetail.offline", 15).exists)
        openReader()
        openAIMenuEntry("book.find", "Find in Book")
        let localField = wait("find.field")
        localField.tap()
        localField.typeText("lamplighters\n")
        XCTAssertTrue(wait("find.result.0", 10).exists)
        XCTAssertTrue(wait("find.localBanner").exists, "it says only downloaded text was searched")
        XCTAssertFalse(anyText(containing: "Part 3").exists, "nothing unread")
        snap("find-08-downloaded")
    }

    // MARK: - Shelf Tools & Search Inside Books

    func testShelfToolsAndSearchInsideBooks() {
        launch(["-aiBooks"])
        showBooksShelf()
        XCTAssertTrue(wait("shelf.tools", 10).exists)
        XCTAssertTrue(wait("shelf.tools.mood").exists)
        XCTAssertTrue(wait("shelf.tools.search").exists)
        XCTAssertTrue(wait("shelf.tools.year").exists)
        snap("tools-01-shelf")

        wait("shelf.tools.search").tap()
        let field = wait("find.field")
        field.tap()
        field.typeText("map\n")
        let hit = wait("find.result.0", 10)
        XCTAssertTrue(anyText(containing: "Notes from a Lighthouse").exists)
        XCTAssertTrue(anyText(containing: "The Patient Orchard").exists)
        snap("search-books-01-results")

        hit.tap()
        XCTAssertTrue(wait("book.page", 40).exists, "tapping a cross-book result opens the book at the passage")
        XCTAssertTrue(wait("ask.back", 10).exists, "opened to look: the book's own page is kept")
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 1"].waitForExistence(timeout: 20))
        snap("search-books-02-opened")
        wait("ask.back").tap()
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 20), "back at the reader's own page")
    }

    func testShelfToolsShownWhenShelvesEmpty() {
        launch(["-aiBooks", "-aiState", "empty"])
        showBooksShelf()
        wait("book.b-1")
        XCTAssertFalse(element("shelf.next").exists)
        XCTAssertTrue(wait("shelf.tools", 10).exists, "tools row still shows when AI is on and books exist")
        snap("tools-02-no-shelves")
    }

    // MARK: - Character Connections

    func testCharacterConnections() {
        launch()
        openBook("b-1")
        openReader()
        openAIMenuEntry(nil, "Who's Who")

        let wren = wait("who.item.Wren Halloway", 10)
        sleep(1)
        snap("connections-01-whos-who")
        // Half a screen tall on iPhone: the last names are built only once scrolled to.
        scrollTo("who.item.The lower-town bells")
        scrollTo("who.item.Wren Halloway", up: true)

        wren.tap()
        XCTAssertTrue(wait("connections.graph", 8).exists)
        let clerkNode = wait("connections.node.The clerk")
        XCTAssertTrue(wait("connections.row.The clerk").exists)
        snap("connections-02-graph-and-list")

        clerkNode.tap()
        XCTAssertTrue(wait("connections.graph", 8).exists)
        XCTAssertTrue(wait("connections.row.Wren Halloway").exists)
        snap("connections-03-recentred")
        let worksFor = anyText(containing: "Wren Halloway works for them")
        let area: XCUIElement = app.popovers.firstMatch.exists ? app.popovers.firstMatch : app
        for _ in 0..<8 where !worksFor.exists {
            area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
                .press(forDuration: 0.05, thenDragTo: area.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)))
        }
        XCTAssertTrue(worksFor.exists, "the list says which way the work goes")
        snap("connections-04-list")

        if app.popovers.firstMatch.exists {
            dismissPopover()
        } else {
            // Back through both pages, each by its own title's bar: the reader has a bar too.
            for name in ["The clerk", "Wren Halloway"] {
                app.navigationBars[name].buttons.firstMatch.tap()
                sleep(1)
            }
            wait("who.done").tap()
        }
    }

    // MARK: - Pick by Mood

    func testPickByMoodAndPolling() {
        launch()
        showBooksShelf()
        wait("shelf.tools.mood", 10).tap()

        XCTAssertTrue(wait("mood.field").exists)
        let chip = wait("mood.chip.0")
        snap("mood-01-empty")

        chip.tap()
        XCTAssertTrue(wait("mood.pending", 10).exists)
        XCTAssertTrue(wait("mood.pick.0").exists)
        snap("mood-02-pending")

        // Closing and reopening preserves the mood and picks up polling.
        wait("mood.done").tap()
        XCTAssertTrue(element("mood.field").waitForNonExistence(timeout: 4))
        wait("shelf.tools.mood").tap()
        XCTAssertTrue(wait("mood.pick.0", 5).exists)
        XCTAssertTrue(element("mood.pending").waitForNonExistence(timeout: 20), "real picks replace quick ideas")
        XCTAssertTrue(anyText(containing: "Picked for this mood").exists)
        snap("mood-03-ready")

        wait("mood.pick.0").tap()
        XCTAssertTrue(wait("bookdetail.title", 8).exists)
        snap("mood-04-opened-book")
    }

    func testPickByMoodStates() {
        launch(["-pickState", "slow"])
        showBooksShelf()
        wait("shelf.tools.mood", 10).tap()
        wait("mood.chip.1").tap()
        XCTAssertTrue(wait("mood.pending", 10).exists)
        snap("mood-05-slow")
        app.terminate()

        launch(["-pickState", "limited"])
        showBooksShelf()
        wait("shelf.tools.mood", 10).tap()
        let field = wait("mood.field")
        field.tap()
        field.typeText("Cosy mystery\n")
        XCTAssertTrue(anyText(containing: "Too many picks").waitForExistence(timeout: 10))
        snap("mood-06-limited")
        app.terminate()

        launch(["-pickState", "fallback"])
        showBooksShelf()
        wait("shelf.tools.mood", 10).tap()
        wait("mood.chip.2").tap()
        XCTAssertTrue(wait("mood.pick.0", 10).exists)
        XCTAssertFalse(element("mood.pending").exists)
        snap("mood-07-fallback")
    }

    // MARK: - Year in Books

    func testYearInBooksAndStates() {
        launch()
        showBooksShelf()
        wait("shelf.tools.year", 10).tap()

        XCTAssertTrue(wait("year.finished", 10).exists)
        XCTAssertTrue(wait("year.cover.0").exists)
        XCTAssertTrue(wait("year.summary").exists)
        snap("year-01-full")

        wait("year.prev").tap()
        XCTAssertTrue(wait("year.cover.0", 10).exists)
        snap("year-02-previous-year")

        wait("year.next").tap()
        wait("year.cover.0", 10).tap()
        XCTAssertTrue(wait("bookdetail.title", 8).exists)
        snap("year-03-opened-book")
        app.terminate()

        launch(["-wrappedState", "pending"])
        showBooksShelf()
        wait("shelf.tools.year", 10).tap()
        let pendingSummary = wait("year.summary", 10)
        XCTAssertTrue(pendingSummary.label.contains("Being written") || anyText(containing: "Being written").exists)
        snap("year-04-pending")
        wait("year.done").tap()
        app.terminate()

        launch(["-wrappedState", "empty"])
        showBooksShelf()
        wait("shelf.tools.year", 10).tap()
        XCTAssertTrue(anyText(containing: "No Books Finished").waitForExistence(timeout: 10))
        snap("year-05-empty")
        wait("year.done").tap()
    }
}
