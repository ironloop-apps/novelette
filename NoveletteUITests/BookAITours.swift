import XCTest

/// The server's AI book tools against the sample server: tags on the book page, recaps in the
/// contents, "previously on" after a break, People from the reader's menu, and every state
/// where there is nothing to show (nothing written yet, server unreachable, feature off).
final class BookAITours: ScreenshotTests {
    private func openBookPage() {
        showBooksShelf()
        wait("book.b-1").tap()
        wait("bookdetail.title")
        sleep(1) // the detail (with its tags) arrives after the page
    }

    private func openReader() {
        wait("bookdetail.read").tap()
        // WebKit's page process can take tens of seconds to start on a loaded CI simulator.
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 40), "book content should render")
        wait("book.page")
    }

    /// The reader's bars: a tap high on the page, clear of the card at its foot.
    private func showBookControls() {
        if !element("book.close").exists { tapAt(0.5, 0.3) }
        wait("book.close")
    }

    private func menuItem(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func anyText(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Done on iPhone; a tap outside the popover on iPad. A search hides the sheet's title bar
    /// on iPhone, so it is ended first.
    private func closePanel(_ marker: String, title: String) {
        for _ in 0..<3 where element(marker).exists {
            if app.popovers.firstMatch.exists { dismissPopover(); sleep(1); continue }
            let done = app.navigationBars[title].buttons["Done"]
            if done.exists && done.isHittable { done.tap(); sleep(1); continue }
            // An active search hides the sheet's Done; its own close (×) or Cancel ends it first.
            // The reader's close button is never the one meant here.
            let ends = app.buttons.matching(NSPredicate(format: "label IN %@ AND identifier != 'book.close'", ["Cancel", "close", "Close"]))
            for i in 0..<ends.count where ends.element(boundBy: i).isHittable {
                ends.element(boundBy: i).tap()
                break
            }
            sleep(1)
        }
        XCTAssertTrue(element(marker).waitForNonExistence(timeout: 4), "\(title) closes")
    }

    private func closeReader() {
        showBookControls()
        let web = wait("book.web")
        wait("book.close").tap()
        XCTAssertTrue(web.waitForNonExistence(timeout: 5), "the close button closes the book")
    }

    /// Back after five days: tags on the page, recaps in Go To, the card on opening, and
    /// People from the menu, searchable and only as far as the reader has got.
    func testPreviouslyOnAndWhosWho() {
        launch(["-aiGap"])
        openBookPage()
        XCTAssertTrue(scrollTo("bookdetail.tags").exists, "the book page shows its AI tags")
        XCTAssertFalse(element("bookdetail.notes").exists, "its content notes wait for a tap")
        scrollTo("bookdetail.notes.show").tap()
        XCTAssertTrue(wait("bookdetail.notes").label.contains("Shipwreck"), "and are there after one")
        XCTAssertTrue(anyText(containing: "Tagged by AI").exists, "the tags say they are AI-written")
        snap("ai-01-book-page-tags")

        scrollTo("bookdetail.goto", up: true).tap()
        let recap = wait("contents.recap.nav-0")
        XCTAssertFalse(element("contents.recap.nav-1").exists, "the section being read has no recap")
        XCTAssertFalse(element("contents.recaptext.nav-0").exists, "recaps start folded")
        XCTAssertTrue(recap.label.contains("still smoking"), "a finished chapter has its one line: \(recap.label)")
        snap("ai-02a-goto-lines")
        recap.tap()
        let text = wait("contents.recaptext.nav-0")
        XCTAssertTrue(text.label.contains("Summarized by AI"), "an open recap says it is AI-written: \(text.label)")
        XCTAssertFalse(recap.label.contains("smoking"), "the recap takes its line's place")
        sleep(1)
        snap("ai-02-goto-recap-open")
        closePanel("contents.nav-0", title: "Contents")

        openReader()
        let card = wait("previously.card", 15)
        XCTAssertTrue(element("previously.text").label.contains("cold city"), "the card shows the stitched paragraph")
        XCTAssertTrue(element("previously.model").label.contains("Claude"), "the card names the model: \(element("previously.model").label)")
        // A short recap makes a short card: it hugs its text instead of filling its maximum.
        XCTAssertLessThan(card.frame.height, app.frame.height * 0.4, "the card is \(card.frame.height) of \(app.frame.height) tall")
        sleep(1)
        snap("ai-03-previously-on-return")
        // One tap on the page puts it away, and does only that.
        tapAt(0.5, 0.3)
        XCTAssertTrue(card.waitForNonExistence(timeout: 3), "a tap on the page closes the card")
        XCTAssertFalse(element("book.close").exists, "the tap that closed the card did not also bring up the bars")

        // At the side the tap turns the page as well.
        app.terminate()
        launch(["-aiGap"])
        openBookPage()
        openReader()
        wait("previously.card", 15)
        let page = element("book.page").label
        tapAt(0.95, 0.5)
        XCTAssertTrue(element("previously.card").waitForNonExistence(timeout: 3))
        let turned = expectation(for: NSPredicate(format: "label != %@", page), evaluatedWith: element("book.page"))
        XCTAssertEqual(XCTWaiter.wait(for: [turned], timeout: 5), .completed, "a tap at the edge closes the card and turns the page")

        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("People").waitForExistence(timeout: 3), "the reader's menu offers People")
        XCTAssertTrue(menuItem("Catch Up").exists, "and Catch Up")
        sleep(1)
        snap("ai-04-reader-menu")
        menuItem("People").tap()
        XCTAssertTrue(wait("who.item.Wren Halloway").exists, "names from finished sections are listed")
        XCTAssertFalse(element("who.item.The lamplighters").exists, "a name first met in the section being read stays hidden")
        sleep(1)
        snap("ai-05-whos-who")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText("bells")
        XCTAssertTrue(wait("who.item.The lower-town bells").exists, "search finds a name")
        XCTAssertFalse(element("who.item.Wren Halloway").exists, "search narrows the list")
        snap("ai-06-whos-who-search")
        search.typeText("zz")
        let none = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No Results'")).firstMatch
        XCTAssertTrue(none.waitForExistence(timeout: 3), "a search with no matches says so")
        snap("ai-07-whos-who-no-results")
        closePanel("who.list", title: "People")
    }

    /// People over a sepia page in a dark app, pulled from half to full height: recorded to
    /// see the move (a phone showed it jumping and changing colour at full height).
    func testWhosWhoFullHeightInSepia() {
        launch(["-readerTheme", "sepia"])
        openBookPage()
        openReader()
        if element("previously.card").waitForExistence(timeout: 5) { tapAt(0.5, 0.3); sleep(1) }
        showBookControls()
        wait("book.more").tap()
        menuItem("People").tap()
        let list = wait("who.list")
        sleep(2)
        print("who: half \(list.frame)")
        snap("ai-08-whos-who-half")
        // On iPad it has one height, and a drag down closes it (see SheetTours).
        if UIDevice.current.userInterfaceIdiom == .pad { return }
        let grabber = app.navigationBars["People"]
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        sleep(2)
        print("who: full \(list.frame)")
        snap("ai-09-whos-who-full")
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        sleep(2)
        print("who: back to half \(list.frame)")
        snap("ai-10-whos-who-half-again")
    }

    /// Every sheet a book opens, over a sepia page in a dark app, at half and at full height:
    /// its surface stays the page's colour (it turned white at full height on a phone).
    func testEverySheetStaysSepiaAtFullHeight() throws {
        launch(["-readerTheme", "sepia"])
        openBookPage()
        openReader()
        if element("previously.card").waitForExistence(timeout: 5) { tapAt(0.5, 0.3); sleep(1) }
        let sheets: [(title: String, open: () -> Void)] = [
            ("Reading", { self.wait("book.settings").tap() }),
            ("Contents", { self.wait("book.contents").tap() }),
            ("Ask", { self.wait("book.more").tap(); self.menuItem("Ask").tap() }),
            ("Find in Book", { self.wait("book.more").tap(); self.menuItem("Find in Book").tap() }),
            ("People", { self.wait("book.more").tap(); self.menuItem("People").tap() }),
        ]
        for (i, sheet) in sheets.enumerated() {
            showBookControls()
            sheet.open()
            // Find stands beside the page on iPad, without a title.
            let beside = sheet.title == "Find in Book" && UIDevice.current.userInterfaceIdiom == .pad
            let bar = beside ? element("find.field") : app.navigationBars[sheet.title]
            XCTAssertTrue(bar.waitForExistence(timeout: 5), "\(sheet.title) opens")
            sleep(1)
            snap("sepia-\(i)-half")
            assertSepia(under: bar, "\(sheet.title) at half height")
            // One height on iPad: the settings in a popover, everything else in a sheet.
            if UIDevice.current.userInterfaceIdiom == .pad {
                if app.popovers.firstMatch.exists { dismissPopover() } else { bar.buttons["Done"].tap() }
                XCTAssertTrue(bar.waitForNonExistence(timeout: 4), "\(sheet.title) closes")
                continue
            }
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.04)))
            sleep(2)
            XCTAssertLessThan(bar.frame.minY, app.frame.height * 0.2, "\(sheet.title) is at full height")
            snap("sepia-\(i)-full")
            assertSepia(under: bar, "\(sheet.title) at full height")
            bar.buttons["Done"].tap()
            XCTAssertTrue(bar.waitForNonExistence(timeout: 4), "\(sheet.title) closes")
        }
    }

    /// The chapter reader's own sheets: the chapter list and the reading settings.
    func testChapterReaderSheetsStaySepia() throws {
        launch(["-readerTheme", "sepia"])
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state")
        for (i, sheet) in [("reader.chapters", "Chapters"), ("reader.settings", "Reading")].enumerated() {
            sleep(1)
            if !element(sheet.0).exists { tapAt(0.5, 0.5) }
            wait(sheet.0).tap()
            let bar = app.navigationBars[sheet.1]
            XCTAssertTrue(bar.waitForExistence(timeout: 5), "\(sheet.1) opens")
            if UIDevice.current.userInterfaceIdiom != .pad, bar.frame.minY > app.frame.height * 0.2 {
                bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                    .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.04)))
            }
            sleep(2)
            snap("sepia-novel-\(i)")
            assertSepia(under: bar, sheet.1)
            if app.popovers.firstMatch.exists { dismissPopover() } else { bar.buttons["Done"].tap() }
            XCTAssertTrue(bar.waitForNonExistence(timeout: 4), "\(sheet.1) closes")
        }
    }

    /// The reader's controls stay while their own menu is open, and hide by themselves after it.
    func testControlsStayWhileTheirMenuIsOpen() {
        launch(["-readerAutoHide", "3.5"])
        openBookPage()
        openReader()
        sleep(5)
        if !element("book.more").exists { tapAt(0.5, 0.3) }
        wait("book.more").tap()
        // One the bar itself has no button for: an iPad's has People.
        XCTAssertTrue(menuItem("Timeline").waitForExistence(timeout: 3))
        sleep(6)
        snap("ai-16-menu-held-open")
        XCTAssertTrue(menuItem("Timeline").exists, "the menu is still open")
        tapAt(0.5, 0.75) // closes the menu
        XCTAssertTrue(menuItem("Timeline").waitForNonExistence(timeout: 3), "the menu closes")
        // An open menu hides everything else from the test, so this is seen once it has closed.
        XCTAssertTrue(element("book.more").waitForExistence(timeout: 1), "the controls it hung from are still there")
        XCTAssertTrue(element("book.close").waitForNonExistence(timeout: 9), "the controls then hide by themselves")
        tapAt(0.5, 0.3)
        XCTAssertTrue(element("book.more").waitForExistence(timeout: 2), "and come back whole")
        snap("ai-17-controls-back")
    }

    /// Back from a section's first page is the last page of the one before it.
    func testBackFromASectionStartOpensItsLastPage() {
        launch()
        openBookPage()
        openReader()
        sleep(3)
        func place() -> (page: Int, count: Int, text: String) {
            let e = element("book.page"), n = e.label.split(separator: " ").compactMap { Int($0) }
            return (n.first ?? 0, n.last ?? 0, e.label + " " + ((e.value as? String) ?? ""))
        }
        func back() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)))
            sleep(2)
        }
        for _ in 0..<12 where place().page > 1 { back() }
        XCTAssertEqual(place().page, 1, "at the section's first page: \(place().text)")
        back()
        waitForBookPage("Part 1") // the fonts have arrived and the page has settled
        let now = place()
        snap("ai-15-back-into-last-page")
        XCTAssertGreaterThan(now.count, 1, now.text)
        XCTAssertEqual(now.page, now.count, "the previous section opens at its last page: \(now.text)")
        back()
        waitForBookPage()
        XCTAssertEqual(place().page, now.count - 1, "and back again is the page before that: \(place().text)")
    }

    /// Recaps in the reader's contents, and the AI settings.
    func testMenuRecapsAndSettings() {
        launch()
        openBookPage()
        openReader()
        sleep(3)
        XCTAssertFalse(element("previously.card").exists, "a book read recently opens without the card")

        showBookControls()
        wait("book.contents").tap()
        wait("contents.recap.nav-0").tap()
        XCTAssertTrue(wait("contents.recaptext.nav-0").exists, "the recap opens in place")
        XCTAssertFalse(element("contents.recap.nav-2").exists, "no recap for a section not yet read")
        sleep(1)
        snap("ai-09-reader-contents-recap")
        closePanel("contents.nav-0", title: "Contents")
        closeReader()

        tab("Settings").tap()
        scrollTo("settings.ai").tap()
        XCTAssertTrue(wait("ai.server").label.contains("Claude") || anyText(containing: "Claude").exists, "settings name the server's model")
        sleep(1)
        snap("ai-10-settings")
    }

    /// The server has the feature on but has written nothing for this book yet: no tags, no
    /// recaps, no card after a break, and the menu says when the tools will have something.
    func testNothingWrittenYet() {
        launch(["-aiState", "empty", "-aiGap"])
        openBookPage()
        sleep(1)
        XCTAssertFalse(element("bookdetail.tags").exists, "no tags row without tags")
        wait("bookdetail.goto").tap()
        wait("contents.nav-0")
        XCTAssertFalse(element("contents.recap.nav-0").exists, "no recap control without a recap")
        closePanel("contents.nav-0", title: "Contents")

        openReader()
        sleep(4)
        XCTAssertFalse(element("previously.card").exists, "no card when there is nothing to recap")
        showBookControls()
        wait("book.more").tap()
        let who = menuItem("People")
        XCTAssertTrue(who.waitForExistence(timeout: 3))
        XCTAssertTrue(who.isEnabled, "nothing in the menu is greyed")
        who.tap()
        XCTAssertTrue(wait("ai.waiting", 6).label.contains("haven't been written down yet"), "People opens, and says why it is empty")
        sleep(1)
        snap("ai-11-people-nothing-yet")
    }

    /// The AI requests fail to connect: the tools say so instead of showing nothing or spinning.
    func testServerUnreachable() {
        launch(["-aiState", "offline"])
        openBookPage()
        openReader()
        sleep(2)
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("People").waitForExistence(timeout: 3))
        menuItem("People").tap()
        XCTAssertTrue(wait("ai.waiting", 6).label.contains("Can't connect"), "it says it is offline")
        XCTAssertTrue(element("ai.retry").exists, "with a way to try again")
        sleep(1)
        snap("ai-12-people-unreachable")
    }

    /// The feature is off on the server: no AI anywhere, and Settings says why.
    func testFeatureOff() {
        launch(["-aiState", "off", "-aiGap"])
        openBookPage()
        XCTAssertFalse(element("bookdetail.tags").exists)
        openReader()
        sleep(3)
        XCTAssertFalse(element("previously.card").exists)
        showBookControls()
        // The ••• menu stays for the book's own actions, with no AI tool in it.
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Mark as Finished").waitForExistence(timeout: 3), "the book's own actions stay")
        for gone in ["Catch Up", "People", "Ask"] {
            XCTAssertFalse(menuItem(gone).exists, "no \(gone) when the server has the feature off")
        }
        XCTAssertTrue(menuItem("Find in Book").exists, "Find in Book isn't AI")
        snap("ai-13-reader-feature-off")
        tapAt(0.5, 0.8)
        sleep(1)
        closeReader()

        tab("Settings").tap()
        scrollTo("settings.ai").tap()
        XCTAssertTrue(wait("ai.server").label.contains("Off") || anyText(containing: "turned off on the server").exists,
                      "settings say the server has it off")
        sleep(1)
        snap("ai-14-settings-feature-off")
    }

    // MARK: Series, word explanations, shelves and Get it

    /// The Library reopens on the shelf it was left on (Novels or Books): waits for the switch, not a tile.
    private func showBooksShelf() {
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
    }

    private func openBook(_ id: String) {
        showBooksShelf()
        // Below the shelves on a phone: scrolled to.
        scrollTo("book.\(id)").tap()
        wait("bookdetail.title")
        sleep(1)
    }

    /// A series' second book: Catch Up on its page has the earlier books, one by one; it is offered
    /// when the book is opened for the first time, and in the reader.
    func testEarlierBooks() {
        launch(["-aiBooks"])
        openBook("b-3")
        let row = wait("bookdetail.story")
        XCTAssertTrue(row.label.contains("Summarized by AI"), "the row says it is AI-written: \(row.label)")
        let place = row.frame
        sleep(3)
        XCTAssertEqual(row.frame, place, "what comes later about the book doesn't move the row")
        snap("x-01-book-page-story-row")
        row.tap()
        XCTAssertTrue(wait("story.text").label.contains("Gull Rock"), "the combined story so far shows first")
        XCTAssertFalse(element("brief.working").exists, "no scene to explain in a book not opened yet")
        sleep(1)
        snap("x-02-story-so-far")
        wait("story.volume.b-1").tap()
        XCTAssertTrue(wait("story.volume.text").label.contains("Who's who"), "each earlier book has its own recap")
        sleep(1)
        snap("x-03-earlier-book-recap")
        app.navigationBars["Notes from a Lighthouse"].buttons.firstMatch.tap()
        closePanel("catchup.done", title: "Catch Up")
        // The first book of the series has nothing before it.
        app.navigationBars.buttons.firstMatch.tap()
        openBook("b-1")
        XCTAssertFalse(element("bookdetail.story").exists, "the first book has no story so far")
        app.navigationBars.buttons.firstMatch.tap()

        openBook("b-3")
        openReader()
        let offer = wait("seriesoffer.card", 15)
        sleep(1)
        snap("x-04-series-offer-on-open")
        wait("seriesoffer.read").tap()
        XCTAssertTrue(offer.waitForNonExistence(timeout: 3), "the offer goes once taken up")
        XCTAssertTrue(wait("story.text").exists, "the offer opens the earlier books")
        closePanel("catchup.done", title: "Catch Up")
        showBookControls()
        wait("book.catchup").tap()
        XCTAssertTrue(wait("story.text").exists, "and so does the button")
        sleep(1)
        snap("x-05-reader-earlier-books")
    }

    /// Nothing written yet: the row and the sheet say so, and empty shelves are hidden.
    func testEarlierBooksPendingAndNoShelves() {
        launch(["-aiBooks", "-aiState", "empty"])
        showBooksShelf()
        wait("book.b-1")
        sleep(2)
        XCTAssertFalse(element("shelf.next").exists, "an empty shelf is hidden")
        XCTAssertFalse(element("shelf.discover").exists)
        snap("x-06-books-no-shelves")
        openBook("b-3")
        let row = wait("bookdetail.story")
        XCTAssertTrue(row.label.contains("Being written"), "the row says the recap is coming: \(row.label)")
        row.tap()
        XCTAssertTrue(wait("story.volume.b-1").label.contains("Being written"), "it opens, and says why there is nothing yet")
        sleep(1)
        snap("x-07-earlier-books-pending")
    }

    private func saveWordFromDictionary() {
        tab("Settings").tap()
        scrollTo("settings.dictionaries").tap()
        wait("dictionaries.install.sample-en").tap()
        XCTAssertTrue(wait("dictionaries.installed.sample-en", 10).exists, "the dictionary installs")
        let field = wait("dictionaries.lookup")
        field.tap()
        field.typeText("burning\n")
        wait("lookup.save").tap()
        app.navigationBars.buttons["Done"].tap()
        // On iPad the list of Settings stays beside its page.
        let back = app.navigationBars.buttons.firstMatch
        if back.exists { back.tap() }
        scrollTo("settings.wordbank").tap()
    }

    /// A saved word goes to the server and comes back explained; the explanation shows on its page.
    func testWordExplanation() {
        launch()
        saveWordFromDictionary()
        let entry = wait("wordbank.entry.burning")
        // The meaning arrives under the word once the server has explained it.
        let deadline = Date().addingTimeInterval(15)
        while !entry.label.contains("on fire") && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertTrue(entry.label.contains("on fire"), "the list shows the AI meaning: \(entry.label)")
        snap("x-08-wordbank-with-meaning")
        entry.tap()
        XCTAssertTrue(wait("word.meaning").label.contains("on fire"))
        XCTAssertTrue(element("word.hook").exists, "the memory hook shows")
        XCTAssertTrue(anyText(containing: "Explained by AI").exists, "the explanation says it is AI-written")
        sleep(1)
        snap("x-09-word-detail")
    }

    /// Not explained yet: the word's page says it's coming, without empty fields.
    func testWordExplanationPending() {
        launch(["-aiState", "empty"])
        saveWordFromDictionary()
        wait("wordbank.entry.burning").tap()
        XCTAssertTrue(wait("word.pending", 15).exists, "a word not yet explained says so")
        XCTAssertFalse(element("word.meaning").exists)
        sleep(1)
        snap("x-10-word-detail-pending")
    }

    /// Waits until the Get status reads `text`.
    @discardableResult
    private func waitForStatus(_ text: String, _ timeout: TimeInterval = 10) -> Bool {
        let status = element("get.status")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if status.exists && status.label == text { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("the Get status never read \(text): \(status.exists ? status.label : "none")")
        return false
    }

    /// The shelves above the Books grid, "Not Interested", and Get it from search to the book arriving.
    func testShelvesAndGetIt() {
        launch(["-aiBooks"])
        showBooksShelf()
        XCTAssertTrue(wait("shelf.next", 10).exists, "Next from Your Library shows")
        XCTAssertTrue(wait("shelf.discover").exists, "You Might Like shows")
        XCTAssertTrue(element("shelf.next.b-3").label.contains("The Lighthouse Years"), "each pick says why: \(element("shelf.next.b-3").label)")
        sleep(2)
        snap("x-11-books-shelves")
        element("shelf.next.b-5").press(forDuration: 1.2)
        let notInterested = app.buttons["Not Interested"]
        XCTAssertTrue(notInterested.waitForExistence(timeout: 3), "a pick can be turned down")
        snap("x-12-shelf-context-menu")
        let row = notInterested.frame
        notInterested.tap()
        sleep(1)
        // Which it is when this fails: the menu still open (the tap missed), or closed with the pick still there.
        print("NOT-INTERESTED: row \(row); menu still open after it: \(notInterested.exists)")
        snap("x-12b-after-not-interested")
        XCTAssertFalse(notInterested.exists, "choosing Not Interested closes the menu")
        XCTAssertTrue(element("shelf.next.b-5").waitForNonExistence(timeout: 3), "a turned-down pick leaves the shelf")

        element("shelf.discover.101").tap()
        wait("getsheet.get")
        XCTAssertTrue(element("getsheet.synopsis").exists, "the book's sheet shows its synopsis")
        sleep(1)
        snap("x-13-get-sheet")
        // Cancel while choosing a copy: the sheet stays the book's (a phone showed it turn blank grey).
        wait("getsheet.get").tap()
        wait("get.candidate.c3", 10)
        wait("get.cancel").tap()
        XCTAssertTrue(waitHittable(wait("getsheet.get")), "after Cancel the sheet offers Get again")
        XCTAssertTrue(element("getsheet.synopsis").exists, "and still shows the book")
        snap("x-13b-get-cancelled")
        wait("getsheet.get").tap()
        let epub = wait("get.candidate.c3", 10)
        let mobi = wait("get.candidate.c1")
        XCTAssertLessThan(epub.frame.minY, mobi.frame.minY, "EPUB copies come before other formats")
        sleep(1)
        snap("x-14-get-candidates")
        epub.tap()
        // Nothing downloads on the first tap: the copy's row asks, inline, for a second one.
        let download = wait("get.download", 3)
        XCTAssertTrue(download.exists, "picking a copy asks first")
        snap("x-15-get-confirm")
        download.tap()
        waitForStatus("Downloading to your library")
        sleep(1)
        snap("x-16-get-sent")
        closePanel("getsheet.done", title: "The Glass Lantern")
        let active = wait("get.active")
        snap("x-17-books-active-get")
        active.tap()
        waitForStatus("In your library", 45)
        sleep(1)
        snap("x-18-get-available")
        wait("get.open").tap()
        XCTAssertTrue(wait("book.page", 40).exists, "Read Now opens the book")
    }

    /// Several books at once: a second Get while the first is on its way, one row counting them,
    /// and the list, where each has its own page.
    func testGetSeveralBooks() {
        launch(["-aiBooks"])
        showBooksShelf()
        wait("shelf.discover.102", 10).tap()
        wait("getsheet.get").tap()
        wait("get.candidate.c3", 10).tap()
        wait("get.download", 3).tap()
        waitForStatus("Downloading to your library")
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.done").waitForNonExistence(timeout: 5))

        wait("shelf.discover.103").tap()
        XCTAssertTrue(waitHittable(wait("getsheet.get")), "another book can be fetched meanwhile")
        wait("getsheet.get").tap()
        wait("get.candidate.c3", 10)
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.done").waitForNonExistence(timeout: 5))

        let row = wait("get.active")
        XCTAssertTrue(row.label.contains("1 book on the way"), "the row counts them: \(row.label)")
        XCTAssertTrue(row.label.contains("1 to choose"), row.label)
        sleep(1)
        snap("x-30-several-row")
        row.tap()
        let second = wait("get.list.The Cartographer's Daughter")
        XCTAssertTrue(second.exists, "the list has both books")
        sleep(1)
        snap("x-31-several-list")
        second.tap()
        wait("get.candidate.c3").tap()
        wait("get.download", 3).tap()
        waitForStatus("Downloading to your library")
        sleep(1)
        snap("x-32-several-page")
        app.navigationBars["The Cartographer's Daughter"].buttons.firstMatch.tap() // back to the list, where Done is
        wait("getstatus.done").tap()
        XCTAssertTrue(element("getstatus.done").waitForNonExistence(timeout: 5))
        XCTAssertTrue(wait("get.active").label.contains("2 books on the way"), element("get.active").label)
        snap("x-33-several-row-two")
    }

    /// See All on You Might Like: the picks, then the rest of the pool; filtered by source, and a
    /// book opens its sheet.
    func testDiscoverSeeAll() {
        launch(["-aiBooks"])
        showBooksShelf()
        wait("shelf.discover.all", 10).tap()
        XCTAssertTrue(wait("discover.row.101").exists, "the AI's picks lead")
        XCTAssertTrue(wait("discover.row.104").exists, "the rest of the pool follows")
        sleep(1)
        snap("x-19-discover-all")
        wait("discover.filter").tap()
        let byAuthor = app.buttons["More by Authors You Like"]
        XCTAssertTrue(byAuthor.waitForExistence(timeout: 3), "the filter offers the pool's sources")
        snap("x-20-discover-filter")
        byAuthor.tap()
        XCTAssertTrue(element("discover.row.101").waitForNonExistence(timeout: 3), "a source filter narrows the list")
        XCTAssertTrue(element("discover.row.104").exists)
        snap("x-21-discover-filtered")
        element("discover.row.104").tap()
        XCTAssertTrue(wait("getsheet.get").exists, "a book opens its sheet")
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.get").waitForNonExistence(timeout: 3))
        // Last: on the simulator, ending a search (its × button) left the app never idle for the
        // test runner, though nothing on screen moved.
        wait("discover.filter").tap()
        app.buttons["All Sources"].tap()
        openSearch("Title, Author, or What It's About").typeText("Lune")
        XCTAssertTrue(wait("discover.row.105").exists, "search finds a book by its author")
        XCTAssertFalse(element("discover.row.101").exists, "and narrows the list")
        snap("x-19b-discover-search")
    }

    /// Get it when nothing is found, and when the server refuses another search.
    func testGetItUnhappy() {
        launch(["-aiBooks", "-getState", "notfound"])
        showBooksShelf()
        wait("shelf.discover.102", 10).tap()
        wait("getsheet.get").tap()
        waitForStatus("No copies found")
        XCTAssertTrue(wait("get.retry").exists, "a way to try again")
        sleep(1)
        snap("x-19-get-not-found")
        app.terminate()

        launch(["-aiBooks", "-getState", "ratelimit"])
        showBooksShelf()
        wait("shelf.discover.103", 10).tap()
        wait("getsheet.get").tap()
        XCTAssertTrue(wait("getsheet.error").label.contains("Too many searches"), "the limit is explained")
        sleep(1)
        snap("x-20-get-rate-limited")
    }
}
