import XCTest

/// Who Is This?, I'm Lost, After the Last Page, What to Read Next, New Recommendations and the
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

    /// With `-whoDemo` the card comes over the page as soon as it has settled.
    private func openReaderToTheCard() {
        wait("bookdetail.read").tap()
        wait("whois.done", 60)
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

    /// In the bar on iPad, first in the menu on iPhone.
    private func openLost() {
        showBookControls()
        if !pad { wait("book.more").tap() }
        let lost = pad ? wait("book.lost") : menuItem("I'm Lost")
        XCTAssertTrue(lost.waitForExistence(timeout: 4), "the reader offers I'm Lost")
        lost.tap()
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

    func testImLost() {
        launch()
        openBookPage()
        openReader()
        openLost()
        XCTAssertTrue(element("brief.part.0").waitForExistence(timeout: 20), "the scene is explained")
        XCTAssertTrue(text(containing: "harbour wall").exists)
        XCTAssertTrue(text(containing: "Wren Halloway").exists, "and who is in it")
        sleep(1)
        snap("five-01-lost")
        scrollTo("brief.model")
        XCTAssertTrue(element("brief.model").label.contains("Claude"), "it names its writer")
        wait("brief.done").tap()
        XCTAssertTrue(element("brief.done").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("book.page").exists, "back on the page")
    }

    func testImLostOffline() {
        launch(["-aiState", "offline"])
        openBookPage()
        openReader()
        openLost()
        XCTAssertTrue(element("brief.retry").waitForExistence(timeout: 10), "it says why, with a way to try again")
        XCTAssertTrue(text(containing: "Can't connect").exists)
        snap("five-02-lost-offline")
    }

    func testWhoIsThis() {
        launch(["-whoDemo", "Halloway"])
        openBookPage()
        openReaderToTheCard()
        XCTAssertTrue(wait("whois.person.Wren Halloway", 15).label.contains("mapmaker"), "a part of a name finds the person")
        sleep(1)
        snap("five-03-who-is-this")
        let ties = element("whois.connections.Wren Halloway")
        XCTAssertTrue(ties.waitForExistence(timeout: 5), "with their connections")
        ties.tap()
        // The rows are under the graph.
        wait("connections.graph")
        sleep(1)
        scrollTo("connections.row.The clerk")
        snap("five-04-who-connections")
    }

    /// Someone who only appears in the part being read isn't told about.
    func testWhoIsThisSomeoneNotMetYet() {
        launch(["-whoDemo", "The harbour master"])
        openBookPage()
        openReaderToTheCard()
        XCTAssertTrue(wait("whois.unknown", 15).label.contains("chapters you've finished"))
        XCTAssertFalse(element("whois.person.The harbour master").exists)
        XCTAssertTrue(element("whois.explain").exists, "the words can be explained instead")
        sleep(1)
        snap("five-05-who-unknown")
        wait("whois.ask").tap()
        XCTAssertEqual(wait("ask.field", 8).value as? String, "Who is The harbour master?", "the question is ready to send")
        snap("five-05b-who-asked")
        element("ask.send").tap()
        XCTAssertTrue(wait("ask.pending").exists)
    }

    func testNewSheetsStaySepia() {
        launch(["-readerTheme", "sepia", "-whoDemo", "Wren"])
        openBookPage()
        openReaderToTheCard()
        wait("whois.person.Wren Halloway", 15)
        checkSepia("Who Is This?", done: "whois.done")
        openLost()
        wait("brief.part.0", 20)
        checkSepia("I'm Lost", done: "brief.done")
        showBookControls()
        wait("book.close").tap()
        sleep(1)
        app.navigationBars.buttons.firstMatch.tap()
        openBookPage("b-2")
        openReaderToTheCard()
        wait("whois.done", 15).tap() // the launch argument opens it in every book
        XCTAssertTrue(element("whois.done").waitForNonExistence(timeout: 5))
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
        XCTAssertTrue(element("end.finish").exists, "and marking the book finished")
        XCTAssertTrue(element("end.next").label.contains("Letters to the Keeper"), "and the next volume")
        sleep(1)
        snap("five-06-the-end")
        wait("afterword.read").tap()
        XCTAssertTrue(wait("brief.finish", 10).exists, "the server still counts the book as unfinished")
        snap("five-07-not-finished")
        wait("brief.finish").tap()
        XCTAssertTrue(element("brief.part.0").waitForExistence(timeout: 20))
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
    /// has the three most used AI tools in one strip with Talk About It and My Theories.
    func testBookPageMenuHasEveryAction() {
        launch()
        openBookPage()
        XCTAssertTrue(wait("bookdetail.previously").exists, "Previously On is on the page of a book begun")
        XCTAssertTrue(element("bookdetail.who").exists, "and Who's Who")
        XCTAssertTrue(element("bookdetail.ask").exists, "and Ask the Book")
        XCTAssertTrue(element("bookdetail.talk").exists, "in one strip with the tools that were there")
        sleep(1)
        snap("five-27-book-page-tools")

        wait("bookdetail.more").tap()
        for (id, title) in [("book.read", "Continue Reading"), ("book.find", "Find in Book"), ("book.lost", "I'm Lost"),
                            ("book.talk", "Talk About the Book"), ("book.theories", "My Theories"),
                            ("book.finish", "Mark as Finished"), ("book.startOver", "Start From Beginning")] {
            XCTAssertTrue(menuItem(id, title).waitForExistence(timeout: 3), "the menu has \(title)")
        }
        XCTAssertFalse(menuItem("book.afterword", "After the Last Page").exists, "nothing about the ending before it")
        XCTAssertFalse(menuItem("book.before", "Before You Start").exists, "nor Before You Start in a book begun")
        sleep(1)
        snap("five-28-book-page-menu")

        // From the page, about the saved place, in the sheet the reader uses.
        menuItem("book.lost", "I'm Lost").tap()
        XCTAssertTrue(element("brief.part.0").waitForExistence(timeout: 20), "I'm Lost opens from the book's page")
        sleep(1)
        snap("five-29-book-page-lost")
        wait("brief.done").tap()
        XCTAssertTrue(element("brief.done").waitForNonExistence(timeout: 5))
    }

    /// Who's Who and Previously On from the book's page go no further than the saved place.
    func testWhosWhoAndPreviouslyOnFromTheBookPage() {
        launch()
        openBookPage()
        wait("bookdetail.who").tap()
        XCTAssertTrue(wait("who.item.Wren Halloway", 15).exists, "Who's Who opens from the book's page")
        XCTAssertFalse(element("who.item.The lamplighters").exists, "a name first met in the section being read stays hidden")
        sleep(1)
        snap("five-30-book-page-who")
        wait("who.done").tap()
        XCTAssertTrue(element("who.list").waitForNonExistence(timeout: 5))

        wait("bookdetail.previously").tap()
        XCTAssertTrue(wait("previously.text", 15).label.contains("cold city"), "the story so far, up to the saved place")
        XCTAssertTrue(element("previously.model").label.contains("Claude"), "it names its writer")
        sleep(1)
        snap("five-31-book-page-previously")
        wait("previously.done").tap()
        XCTAssertTrue(element("previously.done").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("bookdetail.title").exists, "back on the book's page")
    }

    // MARK: Cast Map

    private func tapPerson(_ name: String) {
        wait("castmap.person.\(name)").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func openWhosWho() {
        showBookControls()
        wait("book.more").tap()
        menuItem("Who's Who").tap()
        wait("who.list")
    }

    /// From the book's page: the main people, a person's card, more people, one kind of tie, the list.
    func testCastMap() {
        launch(["-castDemo"])
        openBookPage()
        scrollTo("castmap.open").tap()
        wait("castmap.person.Wren Halloway", 15)
        XCTAssertFalse(element("castmap.person.The cold city").exists, "places stay off the map")
        sleep(1)
        snap("cast-01-map")

        tapPerson("Wren Halloway")
        XCTAssertTrue(wait("castmap.card.connections").exists, "a tap brings up who they are")
        XCTAssertTrue(text(containing: "maps show places").exists)
        sleep(1)
        snap("cast-02-person")
        let card = element("castmap.card.connections").frame
        XCTAssertFalse(element("castmap.person.Wren Halloway").frame.intersects(card), "the card doesn't cover them")
        element("castmap.card.connections").tap()
        XCTAssertTrue(wait("connections.graph").exists, "and their own page")
        app.navigationBars["Wren Halloway"].buttons.firstMatch.tap()
        wait("castmap.card.close").tap()
        XCTAssertTrue(element("castmap.card.close").waitForNonExistence(timeout: 4))

        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'castmap.person.'")).count
        wait("castmap.more").tap()
        sleep(2)
        wait("castmap.fit").tap()
        sleep(1)
        snap("cast-03-more")
        let more = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'castmap.person.'")).count
        XCTAssertGreaterThan(more, first, "Show More brings more people")

        let small = wait("castmap.person.Wren Halloway").frame.width
        element("castmap.person.Wren Halloway").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        sleep(1)
        XCTAssertGreaterThan(wait("castmap.person.Wren Halloway").frame.width, small * 1.2, "a double tap zooms in")
        snap("cast-04-zoomed")
        let before = element("castmap.person.Wren Halloway").frame.midX
        element("castmap.map").swipeLeft()
        sleep(1)
        let moved = element("castmap.person.Wren Halloway")
        XCTAssertTrue(!moved.exists || moved.frame.midX < before - 20, "a drag moves the map")
        wait("castmap.fit").tap()
        sleep(1)
        XCTAssertEqual(wait("castmap.person.Wren Halloway").frame.width, small, accuracy: 3, "the button fits it again")
        if element("castmap.card.close").exists { element("castmap.card.close").tap() }

        wait("castmap.kind.family").tap()
        sleep(1)
        snap("cast-05-family")
        XCTAssertTrue(element("castmap.kind.family").isSelected)
        wait("castmap.mode").tap()
        XCTAssertTrue(wait("castmap.row.Wren Halloway").exists, "the same in words")
        XCTAssertFalse(element("castmap.row.Pim Aldergate").exists, "with the same filter")
        sleep(1)
        snap("cast-06-list")
        wait("castmap.done").tap()
        XCTAssertTrue(wait("bookdetail.title").exists)
    }

    func testCastMapInSepia() {
        launch(["-castDemo", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        openWhosWho()
        wait("castmap.open").tap()
        wait("castmap.person.Wren Halloway", 15)
        sleep(1)
        snap("cast-07-sepia")
        assertSepia(under: app.navigationBars["Cast Map"], "the Cast Map")
        tapPerson("Wren Halloway")
        wait("castmap.card.connections")
        sleep(1)
        snap("cast-08-sepia-person")
        element("castmap.card.connections").tap()
        wait("connections.graph")
        sleep(1)
        snap("cast-09-sepia-connections")
        assertSepia(under: app.navigationBars["Wren Halloway"], "a person's page over the map")
        app.navigationBars["Wren Halloway"].buttons.firstMatch.tap()
        wait("castmap.mode").tap()
        wait("castmap.list")
        sleep(1)
        snap("cast-10-sepia-list")
        assertSepia(under: app.navigationBars["Cast Map"], "the Cast Map's list")
        wait("castmap.done").tap()
        XCTAssertTrue(wait("who.list").exists, "back in Who's Who")
    }

    /// Started over, the book's page forgets everyone the reader hasn't met again.
    func testCastMapGoesWhenTheBookIsStartedOver() {
        launch(["-castDemo"])
        openBookPage()
        scrollTo("castmap.open")
        snap("cast-16-before-starting-over")
        wait("bookdetail.more").tap()
        menuItem("Start From Beginning").tap()
        let sure = app.buttons["Start Over"].firstMatch
        XCTAssertTrue(sure.waitForExistence(timeout: 4))
        sure.tap()
        XCTAssertTrue(element("castmap.open").waitForNonExistence(timeout: 10), "the Cast Map goes with the old place")
        sleep(3)
        XCTAssertFalse(element("castmap.open").exists, "and stays away")
        snap("cast-17-after-starting-over")
    }

    /// The map covers the whole reader: the book's other tools must still answer afterwards.
    func testAskingAfterTheCastMap() {
        launch(["-castDemo"])
        openBookPage()
        openReader()
        openWhosWho()
        wait("castmap.open").tap()
        wait("castmap.person.Wren Halloway", 15)
        wait("castmap.done").tap()
        wait("who.list")
        wait("who.done").tap()
        XCTAssertTrue(element("who.list").waitForNonExistence(timeout: 5))
        showBookControls()
        wait("book.more").tap()
        menuItem("Ask the Book").tap()
        let field = wait("ask.field")
        field.tap()
        field.typeText("Who keeps the map?\n")
        XCTAssertTrue(wait("ask.pending").exists, "the question is sent")
        snap("cast-13-asked-after-the-map")
        XCTAssertTrue(wait("ask.item.1", 40).buttons.matching(identifier: "ask.cite.1").firstMatch.waitForExistence(timeout: 40),
                      "and its answer still arrives")
        snap("cast-14-answered-after-the-map")
        wait("ask.done").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        showBookControls()
        wait("book.more").tap()
        menuItem("Talk About the Book").tap()
        let say = wait("talk.field")
        say.tap()
        say.typeText("And who drew it?")
        wait("talk.send").tap()
        XCTAssertTrue(wait("talk.pending", 8).exists, "Talk About the Book still sends")
        snap("cast-15-talked-after-the-map")
    }

    func testCastMapInDark() {
        launch(["-castDemo", "-readerTheme", "dark"])
        openBookPage()
        openReader()
        openWhosWho()
        wait("castmap.open").tap()
        wait("castmap.person.Wren Halloway", 15)
        sleep(1)
        snap("cast-11-dark")
        tapPerson("Wren Halloway")
        wait("castmap.card.connections")
        sleep(1)
        snap("cast-12-dark-person")
    }

    /// No way in with Character Connections off, nor for a handful of people.
    func testCastMapStaysAwayWhenNotWanted() {
        launch(["-castDemo", "-aiOff", "connections"])
        openBookPage()
        sleep(3)
        XCTAssertFalse(element("castmap.open").exists, "it goes with Character Connections")
        app.terminate()
        launch()
        openBookPage()
        openReader()
        openWhosWho()
        sleep(3)
        XCTAssertFalse(element("castmap.open").exists, "four people don't need a map")
    }

    // MARK: Shelf

    func testWhatToReadNext() {
        launch(["-aiBooks"])
        showBooksShelf()
        wait("shelf.tools.next", 10).tap()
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
        let row = scrollTo(id)
        let inner = row.switches.firstMatch
        if inner.exists { inner.tap() } else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap() }
        let want = on ? "1" : "0"
        let deadline = Date().addingTimeInterval(4)
        while (element(id).value as? String) != want, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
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
        XCTAssertFalse(scrollTo("ai.switch.connections", up: true).isEnabled, "Connections go with Who's Who")
        snap("five-18-settings-some-off")
        for name in ["nextRead", "mood", "recommendations", "tags"] { flip("ai.switch.\(name)", to: false) }
        snap("five-19-settings-choosing-off")

        tab("Library").tap()
        XCTAssertTrue(wait("shelf.tools.search").exists, "searching inside books isn't AI and stays")
        for gone in ["shelf.tools.next", "shelf.tools.mood", "shelf.next", "shelf.discover"] {
            XCTAssertTrue(element(gone).waitForNonExistence(timeout: 4), "\(gone) is gone")
        }
        sleep(1)
        snap("five-20-shelf-tools-off")
        openBookPage()
        XCTAssertFalse(element("bookdetail.tags").exists, "no tags")
        openReader()
        showBookControls()
        XCTAssertFalse(element("book.lost").exists)
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Previously On").waitForExistence(timeout: 3), "what is still on stays")
        XCTAssertTrue(menuItem("Find in Book").exists)
        for gone in ["I'm Lost", "Ask the Book", "Who's Who"] { XCTAssertFalse(menuItem(gone).exists, "\(gone) is gone from the menu") }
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
        XCTAssertEqual(scrollTo("ai.switch.mood", up: true).value as? String, "0", "Pick by Mood is still off")
        tab("Library").tap()
        if !element("shelf.tools.search").exists { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(wait("shelf.discover", 10).exists, "the recommendations are back at once")
        XCTAssertFalse(element("shelf.tools.mood").exists)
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
        for gone in ["I'm Lost", "Ask the Book", "Who's Who", "Previously On"] { XCTAssertFalse(menuItem(gone).exists, "\(gone) is gone") }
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
        wait("find.done").tap()
        sleep(2)
        app.typeKey(.leftArrow, modifierFlags: [])
        sleep(2)
        XCTAssertEqual(page(), first, "the page has the keys again after a panel")
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(element("book.web").waitForNonExistence(timeout: 5), "Command-[ closes the book")
    }
}
