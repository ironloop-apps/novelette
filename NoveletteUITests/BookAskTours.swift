import XCTest

/// Ask and "Explain" tours against the sample server: asking while reading continues,
/// the unobtrusive answer banner, citation jumps with Back to Your Page, empty/failed/rate-limit
/// states, 501 feature-off hiding, and passage explanations.
final class BookAskTours: ScreenshotTests {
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

    private func openAskFromMenu() {
        showBookControls()
        wait("book.more").tap()
        let entry = menuItem("book.ask", "Ask")
        XCTAssertTrue(entry.waitForExistence(timeout: 3), "Ask is in the menu")
        XCTAssertTrue(entry.isEnabled)
        entry.tap()
    }

    /// (a) Earlier question listed, ask a new question, close sheet, keep reading, banner arrives,
    /// View shows the answer, tap citation 1 to jump, then Back to Your Page returns.
    func testAskAndCitationJumpAndReturn() {
        launch(["-answersLater"])
        openBook("b-1")
        openReader()
        openAskFromMenu()

        XCTAssertTrue(wait("ask.item.1").exists, "a question asked on its own stands after the older talk")
        XCTAssertTrue(wait("ask.cite.1").exists)
        snap("ask-01-earlier-questions")

        let field = wait("ask.field")
        field.tap()
        field.typeText("What happened at the harbour?")
        let send = wait("ask.send")
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(wait("ask.pending").exists, "new question shows pending state")
        snap("ask-02-pending")

        wait("ask.done").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))

        // The first tap only puts the bars away.
        if element("book.close").exists { tapAt(0.5, 0.3); sleep(1) }
        let pageBeforeTurn = element("book.page").label
        tapAt(0.92, 0.5)
        sleep(1)
        let pageWhileReading = element("book.page").label
        XCTAssertNotEqual(pageWhileReading, pageBeforeTurn, "reader keeps turning pages while the answer runs")

        // It stays for eight seconds: tapped as soon as it is there, with no second look first.
        let view = wait("ask.banner.view", 40)
        snap("ask-03-banner")
        view.tap()
        let newItem = wait("ask.item.2")
        let cite1 = newItem.buttons.matching(identifier: "ask.cite.1").firstMatch
        XCTAssertTrue(cite1.waitForExistence(timeout: 8), "new answer shows citation 1")
        snap("ask-04-answer-with-citations")

        cite1.tap()
        XCTAssertTrue(wait("ask.back", 15).exists, "Back to Your Page pill appears after jumping")
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 1"].waitForExistence(timeout: 20), "tapping citation 1 jumps to Part 1")
        snap("ask-05-after-citation-jump")

        wait("ask.back").tap()
        XCTAssertTrue(element("ask.back").waitForNonExistence(timeout: 4), "Back to Your Page disappears after use")
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 20), "Back to Your Page returns to Part 2")
        snap("ask-06-returned-to-page")
    }

    /// Asked, then the book closed before the answer: opening it again says it arrived.
    func testAnswerArrivesWithTheBookClosed() {
        launch(["-answersLater"])
        openBook("b-1")
        openReader()
        openAskFromMenu()
        let field = wait("ask.field")
        field.tap()
        field.typeText("Who keeps the map?")
        wait("ask.send").tap()
        wait("ask.pending")
        wait("ask.done").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        showBookControls()
        wait("book.close").tap()
        wait("bookdetail.title")
        sleep(1)
        openReader()
        XCTAssertTrue(wait("ask.banner", 40).exists, "the answer is announced after coming back")
        snap("ask-13-banner-after-reopening")
        XCTAssertTrue(element("ask.banner").waitForNonExistence(timeout: 15), "the banner leaves by itself")
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("book.ask", "Ask").waitForExistence(timeout: 3))
        sleep(1)
        snap("ask-14-menu-new-answer")
    }

    /// (b) Empty state for a book without questions and tapping an example fills the field and sends.
    func testEmptyStateAndExample() {
        launch(["-aiBooks"])
        openBook("b-3")
        openReader()
        if element("seriesoffer.close").waitForExistence(timeout: 5) {
            element("seriesoffer.close").tap()
            sleep(1)
        }
        openAskFromMenu()

        XCTAssertFalse(element("ask.item.0").exists)
        let example = wait("ask.starter.0")
        snap("ask-07-empty-state")

        example.tap()
        let field = wait("ask.field")
        XCTAssertFalse((field.value as? String ?? "").isEmpty, "tapping a starter fills the field")
        wait("ask.send").tap()
        XCTAssertTrue(wait("ask.item.0").exists)
        XCTAssertTrue(wait("ask.pending").exists)
        snap("ask-08-example-sent")
    }

    /// (c) Failed question with Try Again, and rate-limited submission.
    func testFailedAndRateLimited() {
        launch(["-askState", "failed"])
        openBook("b-1")
        openReader()
        openAskFromMenu()

        let field = wait("ask.field")
        field.tap()
        field.typeText("Will this time out?")
        wait("ask.send").tap()
        XCTAssertTrue(wait("ask.retry", 20).exists, "failed answer offers Try Again")
        snap("ask-09-failed")
        wait("ask.retry").tap()
        XCTAssertTrue(wait("ask.pending", 5).exists, "Try Again asks it again")
        app.terminate()

        launch(["-askState", "ratelimit"])
        openBook("b-1")
        openReader()
        openAskFromMenu()

        let limitedField = wait("ask.field")
        limitedField.tap()
        limitedField.typeText("Another question")
        wait("ask.send").tap()
        let error = wait("ask.error", 8)
        XCTAssertTrue(error.label.contains("Too many"), "rate limit explains why: \(error.label)")
        snap("ask-10-ratelimit")
    }

    /// (d) Server 501 hides Ask and Explain for the session; AI off hides the menu.
    func testFeatureOffHidesEntries() {
        launch(["-askState", "off"])
        openBook("b-1")
        openReader()
        openAskFromMenu()
        wait("ask.done").tap()

        showBookControls()
        wait("book.more").tap()
        XCTAssertFalse(menuItem("book.ask", "Ask").exists, "501 hides Ask for the session")
        snap("ask-11-feature-off-501")
        app.terminate()

        launch(["-aiState", "off"])
        openBook("b-1")
        openReader()
        showBookControls()
        // The ••• menu is always there; with the AI off it has only the book's own actions.
        wait("book.more").tap()
        XCTAssertTrue(menuItem("book.finish", "Mark as Finished").waitForExistence(timeout: 3), "the book's own actions stay")
        XCTAssertFalse(menuItem("book.ask", "Ask").exists, "AI off hides Ask")
        XCTAssertFalse(menuItem("book.who", "People").exists, "and the other AI tools")
        snap("ask-12-ai-off")
    }

    /// Put away while it is being written, an explanation says when it is there.
    func testAnExplanationComesOverThePage() {
        launch(["-explainDemo", "-answersLater"])
        openBook("b-1")
        openReader()
        wait("explain.done", 10).tap()
        XCTAssertTrue(element("explain.done").waitForNonExistence(timeout: 4))
        // It stays for eight seconds: tapped as soon as it is there.
        let view = wait("ask.banner.view", 40)
        snap("explain-03-banner")
        view.tap()
        XCTAssertTrue(wait("explain.text", 10).exists, "and leads to it")
        wait("explain.done").tap()
    }

    /// Its banner missed, it waits in the menu until it is opened.
    func testAMissedExplanationWaitsInTheMenu() {
        launch(["-explainDemo", "-answersLater"])
        openBook("b-1")
        openReader()
        wait("explain.done", 10).tap()
        wait("ask.banner.view", 40)
        XCTAssertTrue(element("ask.banner").waitForNonExistence(timeout: 20), "the banner leaves by itself")
        showBookControls()
        wait("book.more").tap()
        let entry = menuItem("book.explanation", "Explanation")
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "it is in the menu")
        sleep(1)
        snap("explain-05-menu")
        entry.tap()
        XCTAssertTrue(wait("explain.text", 10).exists, "and opens from there")
        wait("explain.done").tap()
        XCTAssertTrue(element("explain.done").waitForNonExistence(timeout: 8))
        sleep(3)
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("book.ask", "Ask").waitForExistence(timeout: 5))
        XCTAssertFalse(menuItem("book.explanation", "Explanation").exists, "opened, it is gone from there")
    }

    /// (e) Explain sheet opened via -explainDemo renders known people while waiting and Ask More when done.
    func testExplainDemo() {
        launch(["-explainDemo"])
        openBook("b-1")
        openReader()

        XCTAssertTrue(wait("explain.done", 10).exists, "ExplainSheet opens with -explainDemo")
        XCTAssertTrue(wait("explain.known.Wren Halloway", 6).exists, "known people show immediately while waiting")
        snap("explain-01-pending")

        let text = wait("explain.text", 25)
        XCTAssertTrue(text.label.contains("Wren"), "explanation arrives: \(text.label)")
        snap("explain-02-done")

        wait("explain.askMore", 5).tap()
        XCTAssertTrue(wait("ask.field", 8).exists, "Ask More opens Ask with passage prefilled")
        snap("explain-04-ask-more")
        wait("ask.done").tap()
        XCTAssertTrue(element("ask.done").waitForNonExistence(timeout: 4))
    }
}
