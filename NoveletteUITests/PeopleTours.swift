import XCTest

/// The people of a book: one person's card, wherever a person is tapped. Runs on iPhone and iPad: the
/// card is a low sheet on one and a popover beside the word on the other. The sample casts name
/// their people in the text (SampleCast), and one woman the finished parts don't have.
final class PeopleTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func openBookPage(_ id: String = "b-1") {
        wait("library.shelf", 10)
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

    private func pick(_ id: String, _ title: String) {
        showBookControls()
        wait("book.more").tap()
        let entry = menuItem(id, title)
        XCTAssertTrue(entry.waitForExistence(timeout: 4), "the menu has \(title)")
        entry.tap()
    }

    /// `-whoDemo` holds a name on the page as soon as that has settled, as a finger would.
    private func openTheCard(of name: String, _ more: [String] = []) {
        launch(["-castDemo", "-whoDemo", name] + more)
        openBookPage()
        wait("bookdetail.read").tap()
        wait("person.card", 60)
        sleep(2)
    }

    private func closeTheCard() {
        if app.popovers.firstMatch.exists { dismissPopover() } else { wait("person.close").tap() }
        XCTAssertTrue(element("person.card").waitForNonExistence(timeout: 5), "the card closes")
    }

    // MARK: The card

    /// A name held in the text: who it is, what they are to the others here, where they were last.
    func testACardForANameInTheText() {
        openTheCard(of: "Wren")
        XCTAssertEqual(wait("person.name").label, "Wren Halloway", "a part of a name finds the person")
        XCTAssertTrue(element("person.who").label.contains("mapmaker"))
        XCTAssertTrue(first("person.tie.").exists, "and what somebody on the page is to them")
        let last = wait("person.last", 15)
        XCTAssertTrue(last.label.contains("Last seen"), last.label)
        XCTAssertFalse(last.label.contains("burned every map"), "nothing of what comes later")
        XCTAssertEqual(app.popovers.firstMatch.exists, pad, "beside the word on iPad, a low sheet on iPhone")
        snap("people-01-card")

        // Its place opens to look, and the page left can be gone back to.
        last.tap()
        XCTAssertTrue(wait("ask.back", 20).exists, "the page kept is one tap away")
        sleep(2)
        snap("people-02-last-seen")
        wait("ask.back").tap()
        XCTAssertTrue(element("ask.back").waitForNonExistence(timeout: 5))
        waitForBookPage()
    }

    /// Somebody first met in this part, which nobody has written about yet: the text itself says.
    func testSomebodyNewInThisChapter() {
        openTheCard(of: "Maren")
        let first = wait("person.first", 15)
        XCTAssertTrue(first.label.contains("First named"), first.label)
        XCTAssertTrue(first.label.contains("barrow of eels"), "with the sentence: \(first.label)")
        XCTAssertTrue(element("person.explain").exists, "the words can be explained")
        XCTAssertFalse(element("person.map").exists, "nobody new is on the map")
        snap("people-03-somebody-new")
        wait("person.ask").tap()
        XCTAssertEqual(wait("ask.field", 10).value as? String, "Who is Maren?", "the question is ready to send")
        snap("people-04-asked")
        wait("ask.done").tap()
    }

    func testEveryMention() {
        openTheCard(of: "Wren")
        wait("person.mentions").tap()
        XCTAssertTrue(wait("find.mentions", 15).label.contains("the latest first"))
        XCTAssertTrue(wait("find.result.0").label.contains("Wren"))
        sleep(1)
        snap("people-05-mentions")
        element("find.result.0").tap()
        XCTAssertTrue(wait("ask.back", 20).exists, "a mention opens its page")
    }

    /// Four people of one name: asked, not guessed.
    func testASurnameOfSeveral() {
        openTheChoice()
        snap("people-06-several")
        wait("person.choose.Corin Halloway").tap()
        XCTAssertEqual(wait("person.name").label, "Corin Halloway")
        XCTAssertTrue(wait("person.last", 15).exists)
        sleep(1)
        snap("people-07-chosen")
        wait("person.back").tap()
        XCTAssertTrue(wait("person.choose.Wren Halloway").exists)
    }

    private func openTheChoice() {
        launch(["-castDemo", "-whoDemo", "Halloway"])
        openBookPage()
        wait("bookdetail.read").tap()
        wait("person.choose.Wren Halloway", 60)
        sleep(1)
    }

    func testTheCardInSepiaAndDark() {
        openTheCard(of: "Wren", ["-readerTheme", "sepia"])
        wait("person.last", 15)
        assertSepia(under: element("person.card"), "the card", inset: -9, below: -20)
        snap("people-08-card-sepia")
        if !pad {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)))
            sleep(1)
            snap("people-09-card-sepia-full")
        }
        app.terminate()
        openTheCard(of: "clerk", ["-readerTheme", "dark"])
        wait("person.last", 15)
        snap("people-10-card-dark")
        closeTheCard()
    }

    func testTheCardInLargeText() {
        openTheCard(of: "Wren", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        wait("person.last", 15)
        snap("people-11-card-large-text")
        closeTheCard()
    }

    // MARK: From the other places

    func testTheCardFromWhosWhoAndImLost() {
        launch(["-castDemo", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        pick("book.who", "Who's Who")
        wait("who.item.The clerk", 10).tap()
        XCTAssertTrue(wait("person.card", 8).exists, "a row opens the same card")
        XCTAssertTrue(wait("person.last", 15).exists)
        sleep(1)
        snap("people-12-card-from-whos-who")
        assertSepia(under: app.navigationBars["The clerk"], "the card as a page")
        wait("person.last").tap()
        XCTAssertTrue(wait("ask.back", 20).exists, "and leads to the page")
        wait("ask.back").tap()
        waitForBookPage()

        if pad { showBookControls(); wait("book.lost").tap() } else { pick("book.lost", "I'm Lost") }
        wait("brief.part.0", 25)
        scrollTo("brief.person.Maren Oakes")
        sleep(1)
        snap("people-13-lost-names")
        element("brief.person.Maren Oakes").tap()
        XCTAssertTrue(wait("person.first", 15).label.contains("barrow of eels"), "even somebody new")
        sleep(1)
        snap("people-14-card-from-lost")
    }

    /// From the book's page, for the saved place.
    func testTheCardFromTheBooksPage() {
        launch(["-castDemo"])
        openBookPage()
        wait("bookdetail.who").tap()
        wait("who.item.Wren Halloway", 15).tap()
        XCTAssertTrue(wait("person.card", 8).exists)
        XCTAssertTrue(wait("person.first", 15).exists, "the place it was first named, with the text on the device or without")
        sleep(1)
        snap("people-15-card-from-book-page")
        wait("person.first").tap()
        waitForBookPage(timeout: 60)
        XCTAssertTrue(wait("ask.back", 20).exists, "opened to look: the book's own page is kept")
    }
}
