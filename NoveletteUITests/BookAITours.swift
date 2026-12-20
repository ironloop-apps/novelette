import XCTest

/// The server's AI book tools against the sample server: tags on the book page, recaps in the
/// contents, "previously on" after a break, Who's Who from the reader's menu, and every state
/// where there is nothing to show (nothing written yet, server unreachable, feature off).
final class BookAITours: ScreenshotTests {
    private func openBookPage() {
        wait("library.novel.n-ember")
        app.segmentedControls.buttons["Books"].tap()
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
    /// Who's Who from the menu, searchable and only as far as the reader has got.
    func testPreviouslyOnAndWhosWho() {
        launch(["-aiGap"])
        openBookPage()
        XCTAssertTrue(wait("bookdetail.tags").exists, "the book page shows its AI tags")
        XCTAssertTrue(element("bookdetail.notes").exists, "and its content notes")
        XCTAssertTrue(anyText(containing: "Tagged by AI").exists, "the tags say they are AI-written")
        snap("ai-01-book-page-tags")

        wait("bookdetail.goto").tap()
        let recap = wait("contents.recap.nav-0")
        XCTAssertFalse(element("contents.recap.nav-1").exists, "the section being read has no recap")
        XCTAssertFalse(element("contents.recaptext.nav-0").exists, "recaps start folded")
        recap.tap()
        let text = wait("contents.recaptext.nav-0")
        XCTAssertTrue(text.label.contains("Summarized by AI"), "an open recap says it is AI-written: \(text.label)")
        sleep(1)
        snap("ai-02-goto-recap-open")
        closePanel("contents.nav-0", title: "Contents")

        openReader()
        let card = wait("previously.card", 15)
        XCTAssertTrue(element("previously.text").label.contains("cold city"), "the card shows the stitched paragraph")
        XCTAssertTrue(element("previously.model").label.contains("Qwen3 30B"), "the card names the model: \(element("previously.model").label)")
        // A short recap makes a short card: it hugs its text instead of filling its maximum.
        XCTAssertLessThan(card.frame.height, app.frame.height * 0.4, "the card is \(card.frame.height) of \(app.frame.height) tall")
        sleep(1)
        snap("ai-03-previously-on-return")
        // One tap on the page puts it away, and does only that.
        tapAt(0.5, 0.3)
        XCTAssertTrue(card.waitForNonExistence(timeout: 3), "a tap on the page closes the card")
        XCTAssertFalse(element("book.close").exists, "the tap that closed the card did not also bring up the bars")

        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Who's Who").waitForExistence(timeout: 3), "the reader's menu offers Who's Who")
        XCTAssertTrue(menuItem("Previously On").isEnabled, "and Previously On")
        sleep(1)
        snap("ai-04-reader-menu")
        menuItem("Who's Who").tap()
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
        closePanel("who.list", title: "Who's Who")
    }

    /// Previously On from the menu at any time (turning the page puts it away), recaps in the
    /// reader's contents, and the AI settings.
    func testMenuRecapsAndSettings() {
        launch()
        openBookPage()
        openReader()
        sleep(3)
        XCTAssertFalse(element("previously.card").exists, "a book read recently opens without the card")

        showBookControls()
        wait("book.more").tap()
        menuItem("Previously On").tap()
        let card = wait("previously.card")
        sleep(1)
        snap("ai-08-previously-from-menu")
        // Reading on (a drag to the next page) puts it away.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4)))
        XCTAssertTrue(card.waitForNonExistence(timeout: 8), "turning the page puts the card away [\(element("book.page").label)]")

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
        XCTAssertTrue(wait("ai.server").label.contains("Qwen3 30B") || anyText(containing: "Qwen3 30B").exists, "settings name the server's model")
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
        let who = menuItem("Who's Who")
        XCTAssertTrue(who.waitForExistence(timeout: 3))
        XCTAssertFalse(who.isEnabled, "Who's Who waits for names")
        XCTAssertFalse(menuItem("Previously On").isEnabled, "Previously On waits for recaps")
        XCTAssertTrue(anyText(containing: "After the next AI run").exists, "the menu says when they will come")
        sleep(1)
        snap("ai-11-menu-nothing-yet")
    }

    /// The AI requests fail to connect: the tools say so instead of showing nothing or spinning.
    func testServerUnreachable() {
        launch(["-aiState", "offline"])
        openBookPage()
        openReader()
        sleep(2)
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Who's Who").waitForExistence(timeout: 3))
        XCTAssertFalse(menuItem("Who's Who").isEnabled)
        XCTAssertTrue(anyText(containing: "Can't reach the server").exists, "the menu says the server is out of reach")
        sleep(1)
        snap("ai-12-menu-unreachable")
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
        XCTAssertFalse(element("book.more").exists, "no AI menu when the server has the feature off")
        snap("ai-13-reader-feature-off")
        closeReader()

        tab("Settings").tap()
        scrollTo("settings.ai").tap()
        XCTAssertTrue(wait("ai.server").label.contains("Off") || anyText(containing: "turned off on the server").exists,
                      "settings say the server has it off")
        sleep(1)
        snap("ai-14-settings-feature-off")
    }
}
