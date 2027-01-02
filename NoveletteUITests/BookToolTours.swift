import XCTest

/// Ask, My Theories, Timeline, an unopened book, Word Practice and Ask Your
/// Library, on iPhone and iPad.
final class BookToolTours: ScreenshotTests {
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

    private func pageForward() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4)))
        usleep(900_000)
    }

    private func openMenu() {
        showBookControls()
        wait("book.more").tap()
    }

    private func pick(_ id: String, _ title: String) {
        openMenu()
        let item = menuItem(id, title)
        XCTAssertTrue(item.waitForExistence(timeout: 8), "the menu has \(title)")
        item.tap()
    }

    private func text(containing words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    private func checkSepia(_ title: String, done: String) {
        let bar = app.navigationBars[title]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "\(title) opens")
        sleep(1)
        let name = title.filter(\.isLetter)
        snap("six-sepia-\(name)-open")
        assertSepia(under: bar, "\(title) as it opens")
        if !pad {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.04)))
            sleep(2)
            snap("six-sepia-\(name)-full")
            assertSepia(under: bar, "\(title) at full height")
        }
        wait(done).tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "\(title) closes")
    }

    // MARK: Ask

    func testAskAnswersAndKeepsItsPlace() {
        launch()
        openBookPage()
        openReader()
        pick("book.ask", "Ask")
        XCTAssertTrue(wait("ask.promise", 8).label.contains("read so far"), "it says what it knows")
        XCTAssertTrue(wait("ask.answer.0").exists, "the conversation is where it was left")
        XCTAssertTrue(wait("ask.answer.1").exists, "with the question asked on its own after it")
        let field = wait("ask.field")
        field.tap()
        field.typeText("What is this book about?")
        snap("six-01-ask-typing")
        wait("ask.send").tap()
        XCTAssertTrue(wait("ask.pending").exists, "it says it is thinking")
        XCTAssertTrue(wait("ask.alone", 3).exists, "and that another question now would not follow on from this one")
        XCTAssertTrue(wait("ask.answer.2", 20).label.contains("waiting"))
        XCTAssertTrue(element("ask.alone").waitForNonExistence(timeout: 3))
        sleep(1)
        snap("six-02-ask-answer")
        // A passage is a look-up: the way back is offered.
        app.swipeDown(velocity: .slow)
        let chip = element("ask.item.2").buttons.matching(identifier: "ask.cite.1").firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        XCTAssertTrue(element("ask.done").waitForNonExistence(timeout: 6))
        XCTAssertTrue(element("ask.back").waitForExistence(timeout: 8), "back to the page is offered")
        snap("six-03-ask-passage")
    }

    /// Part of an answer can be taken, not only all of it.
    func testSelectPartOfAnAnswer() {
        launch()
        openBookPage()
        openReader()
        pick("book.ask", "Ask")
        // The last answer: on iPhone the one before it is behind the sheet's bar. Its first words, no link among them.
        wait("ask.answer.1", 10).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 20)).press(forDuration: 1.2)
        let item = app.buttons["Select Text"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        let words = wait("select.text", 8)
        sleep(1)
        words.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: 28)).doubleTap()
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5) || app.buttons["Copy"].exists, "a word is selected, with what can be done with it")
        snap("select-part-of-an-answer")
        wait("select.done").tap()
        XCTAssertTrue(words.waitForNonExistence(timeout: 5))
    }

    func testAskFailedHiddenAndDeleted() {
        launch(["-talkHidden"])
        openBookPage()
        scrollTo("bookdetail.ask").tap()
        XCTAssertTrue(wait("ask.hidden", 8).label.hasPrefix("2 questions"), "it says what is held back")
        let field = wait("ask.field")
        field.tap()
        field.typeText("Tell me again")
        wait("ask.send").tap()
        XCTAssertTrue(wait("ask.retry", 20).exists, "an answer that failed can be asked for again")
        snap("six-04-ask-failed")
        wait("ask.retry").tap()
        XCTAssertTrue(wait("ask.answer.2", 20).exists)
        wait("ask.delete").tap()
        app.buttons["Delete Conversation"].firstMatch.tap()
        XCTAssertTrue(element("ask.item.1").waitForNonExistence(timeout: 8))
        XCTAssertTrue(wait("ask.answer.0").label.contains("cold city"), "the question asked on its own is still there")
        snap("six-05-ask-deleted")
    }

    /// Where the conversation is off, a question goes on its own, in the same place.
    func testAskWithoutTheConversation() {
        launch(["-aiOff", "talk"])
        openBookPage()
        openReader()
        pick("book.ask", "Ask")
        let field = wait("ask.field")
        field.tap()
        field.typeText("What happened at the harbour?")
        wait("ask.send").tap()
        XCTAssertTrue(wait("ask.pending").exists)
        XCTAssertTrue(wait("ask.answer.2", 40).label.contains("warm"))
        snap("six-06-ask-single")
    }

    // MARK: Theories

    func testATheoryIsTwoTapsAway() {
        launch()
        openBookPage()
        openReader()
        pick("book.theories", "My Theories")
        XCTAssertTrue(wait("theories.field", 8).waitForExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "ready to type at once")
        element("theories.field").typeText("The clerk set the fire")
        snap("six-06-theory-typing")
        wait("theories.send").tap()
        XCTAssertTrue(text(containing: "The clerk set the fire").waitForExistence(timeout: 5))
        // Under the list, and the keyboard is still up: a drag low on the screen would land on it.
        if !element("theories.promise").exists { element("theories.list").swipeUp(velocity: .slow) }
        XCTAssertTrue(wait("theories.promise").label.contains("Only you see these"), "nobody looks until the end")
        XCTAssertFalse(element("theory.verdict").exists)
        snap("six-07-theories")
    }

    func testVerdictsComeAfterTheEnd() {
        launch()
        openBookPage("b-2")
        scrollTo("bookdetail.theories").tap()
        XCTAssertTrue(wait("theory.checking", 8).exists, "opened after the end, they are compared")
        XCTAssertFalse(element("theories.field").exists, "a finished book takes no more guesses")
        XCTAssertTrue(wait("theory.verdict", 25).exists)
        XCTAssertTrue(wait("theories.score").label.contains("never settled"))
        snap("six-08-verdicts")
        wait("theories.done").tap()
        scrollTo("bookdetail.afterword").tap()
        wait("brief.part.0", 25)
        scrollTo("afterword.theories")
        snap("six-09-afterword-theories")
    }

    // MARK: Timeline

    func testTimelineMarksThePlace() {
        launch()
        openBookPage()
        openReader()
        pick("book.timeline", "Timeline")
        XCTAssertTrue(wait("timeline.here", 8).label.contains("Part 2"), "you are here")
        sleep(1)
        snap("six-10-timeline")
        wait("timeline.person.Wren Halloway", 5).tap()
        XCTAssertTrue(wait("timeline.event.e2", 4).exists)
        snap("six-10b-timeline-filtered")
        wait("timeline.person.all").tap()
        scrollTo("timeline.event.e1", up: true).tap()
        XCTAssertTrue(element("timeline.done").waitForNonExistence(timeout: 6))
        openMenu()
        XCTAssertTrue(menuItem("book.timeline", "Timeline").exists)
        snap("six-11-menu")
    }

    func testABookToldInOrderHasNoTimeline() {
        launch()
        openBookPage("b-2")
        scrollTo("bookdetail.ask")
        sleep(2)
        XCTAssertFalse(element("bookdetail.timeline").exists)
        snap("six-12-finished-book-page")
    }

    // MARK: An unopened book

    /// What kind of read it is stands on the page itself, and the content notes are there once.
    func testAnUnopenedBookSaysWhatItIs() {
        launch(["-aiBooks"])
        openBookPage("b-3")
        XCTAssertFalse(element("bookdetail.ask").exists, "nothing to ask about before the first page")
        XCTAssertTrue(wait("before.fact.clock", 10).exists, "how long it takes is known at once")
        snap("six-13-unread-book-page")
        XCTAssertTrue(element("before.fact.books.vertical").label.contains("haven't finished"), "a book before it isn't read")
        app.swipeUp()
        XCTAssertTrue(wait("before.kind", 30).exists, "and what kind of read, at the foot of the page once it is written")
        XCTAssertTrue(element("before.fact.gauge.with.needle").exists)
        XCTAssertFalse(element("bookdetail.notes").exists, "content notes wait for a tap")
        scrollTo("bookdetail.notes.show").tap()
        XCTAssertTrue(wait("bookdetail.notes").label.contains("storm"))
        sleep(1)
        snap("six-14-unread-book-notes")
        wait("bookdetail.more").tap()
        sleep(1)
        XCTAssertFalse(menuItem("book.before", "Before You Start").exists)
    }

    // MARK: Word Practice

    private func openPractice() {
        tab("Settings").tap()
        scrollTo("settings.wordbank").tap()
        XCTAssertTrue(wait("wordbank.practice", 10).label.contains("3 words"), "Words says what is due")
        snap("six-16-words")
        wait("wordbank.practice").tap()
        wait("practice.word", 8)
    }

    func testPracticeWithUndo() {
        launch()
        openPractice()
        XCTAssertFalse(element("practice.meaning").exists, "the meaning waits for a tap")
        snap("six-17-practice-front")
        wait("practice.show").tap()
        XCTAssertTrue(wait("practice.meaning").exists)
        sleep(1)
        snap("six-18-practice-back")
        let first = wait("practice.word").label
        wait("practice.good").tap()
        XCTAssertTrue(wait("practice.show").exists)
        let another = expectation(for: NSPredicate(format: "label != %@", first), evaluatedWith: element("practice.word"))
        XCTAssertEqual(XCTWaiter.wait(for: [another], timeout: 6), .completed, "the next word comes")
        sleep(1)
        wait("practice.undo").tap()
        let back = NSPredicate(format: "label == %@", first)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: back, evaluatedWith: element("practice.word"))], timeout: 6), .completed, "the word is back")
        for _ in 0..<3 {
            wait("practice.show").tap()
            wait("practice.easy").tap()
            sleep(1)
        }
        XCTAssertTrue(wait("practice.finished").label.contains("3 words practised"))
        snap("six-19-practice-done")
    }

    func testPracticeOffline() {
        launch(["-practiceOffline"])
        openPractice()
        for _ in 0..<3 {
            wait("practice.show").tap()
            wait("practice.good").tap()
            sleep(1)
        }
        XCTAssertTrue(wait("practice.finished").label.contains("saved here"), "the answers wait to sync")
        XCTAssertTrue(element("practice.retry").exists, "the offline end state offers Try Again")
        snap("six-20-practice-offline")
    }

    // MARK: One search

    /// The words searched for can be asked instead, and the answers stay a tap away.
    func testTheLibraryIsAskedFromTheSearch() {
        launch(["-aiBooks"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        wait("shelf.tools.search", 10).tap()
        XCTAssertTrue(wait("find.example.0").exists)
        XCTAssertFalse(element("find.answers").exists)
        snap("six-21-search-empty")
        element("find.example.0").tap()
        let ask = wait("find.ask")
        XCTAssertTrue(ask.label.contains("unreliable narrator"), "the words in the field: \(ask.label)")
        ask.tap()
        XCTAssertTrue(wait("library.ask.pending").exists)
        XCTAssertTrue(wait("library.ask.answer", 20).exists)
        sleep(1)
        XCTAssertFalse(element("library.ask.cite.3").exists, "a description has no page to open")
        snap("six-22-library-answer")
        wait("library.ask.done").tap()
        XCTAssertTrue(element("library.ask.answer").waitForNonExistence(timeout: 5))
        wait("shelf.tools.search").tap()
        wait("find.answers", 10).tap()
        wait("library.ask.cite.1").tap()
        wait("book.page", 30)
        XCTAssertTrue(element("ask.stay").waitForExistence(timeout: 10), "a passage is a look-up")
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 20), "and its page is there")
        sleep(1)
        snap("six-23-library-passage")
    }

    // MARK: Chapters

    /// The book's files are not its chapters: names, page numbers and the buttons go by the contents.
    func testChaptersGoByTheContents() {
        // The Timeline's line stands in the same place for a page.
        launch(["-splitBook", "-aiOff", "timeline"])
        openBookPage()
        openReader()
        XCTAssertTrue(wait("book.pagesLeft").label.hasSuffix("in chapter"), "the pages left stand at the foot")
        snap("six-39-pages-left")
        showBookControls()
        XCTAssertTrue(app.staticTexts["The Harbour Wall"].waitForExistence(timeout: 5), "the chapter's name shows in a file it only runs on into")
        XCTAssertTrue(element("book.progress").label.contains("in chapter"), element("book.progress").label)
        XCTAssertFalse(element("book.progress").label.hasPrefix("Page 1 "), "it began in the file before")
        snap("six-40-chapter-names")
        wait("book.contents").tap()
        XCTAssertTrue(wait("contents.nav-1").isSelected, "the contents mark it too")
        snap("six-41-contents")
        if app.popovers.firstMatch.exists { tapAt(0.5, 0.9) } else { app.navigationBars["Contents"].buttons["Done"].tap() }
        sleep(1)
        showBookControls()
        let page = element("book.page").label, before = element("book.page").value ?? ""
        wait("book.prev").tap()
        XCTAssertTrue(wait("ask.back", 15).exists, "another chapter is a look, with a way back")
        waitForBookPage("Part 1")
        showBookControls()
        XCTAssertTrue(app.staticTexts["Just looking · The Mapmaker"].waitForExistence(timeout: 5), "the chapter's name, and that the page isn't kept")
        snap("six-42-previous-chapter")
        wait("ask.back").tap()
        waitForBookPage("Part 2")
        XCTAssertEqual(element("book.page").label, page, "back on the very page: \(before) || \(element("book.page").value ?? "")")
    }

    /// A chapter picked in the contents is a look: the page left is one tap away, and the contents
    /// on the book's own page mark where it is.
    func testAChapterPickedInTheContentsKeepsThePlace() {
        launch()
        openBookPage()
        openReader()
        let page = element("book.page").label
        showBookControls()
        wait("book.contents").tap()
        wait("contents.nav-0").tap()
        waitForBookPage("Part 1")
        wait("ask.back", 10).tap()
        waitForBookPage("Part 2")
        XCTAssertEqual(element("book.page").label, page, "\(element("book.page").value ?? "")")
        showBookControls()
        wait("book.close").tap()
        wait("bookdetail.goto").tap()
        XCTAssertTrue(wait("contents.nav-1", 10).isSelected, "the book's page marks the chapter too")
        snap("six-48-contents-book-page")
    }

    /// A book once begun is kept on the device by itself, until its copy is removed.
    func testTheBookBeingReadIsKeptOffline() {
        launch(["-keepOffline"])
        openBookPage()
        openReader()
        pageForward()
        sleep(4) // its place is saved a moment after the turn
        showBookControls()
        wait("book.close").tap()
        XCTAssertTrue(wait("bookdetail.offline", 15).exists, "it is on this device")
        wait("bookdetail.more").tap()
        let remove = menuItem("book.removeOffline", "Remove Offline Copy")
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(element("bookdetail.offline").waitForNonExistence(timeout: 5))
        openReader()
        pageForward()
        sleep(4)
        showBookControls()
        wait("book.close").tap()
        sleep(3)
        XCTAssertFalse(element("bookdetail.offline").exists, "removed, it stays removed")
    }

    /// A picture in the book opens on the whole screen, held or tapped twice.
    func testAPictureOpensOnTheWholeScreen() {
        launch(["-bookPicture"])
        openBookPage()
        openReader()
        showBookControls()
        wait("book.contents").tap()
        wait("contents.nav-0").tap()
        waitForBookPage("Part 1")
        if element("book.close").exists { tapAt(0.5, 0.75); sleep(1) }
        let picture = app.webViews.images.firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 10))
        let page = element("book.page").label
        picture.press(forDuration: 1.2)
        XCTAssertTrue(wait("picture.view", 10).exists, "held, it opens")
        sleep(1)
        snap("six-49-picture")
        wait("picture.close").tap()
        XCTAssertTrue(element("picture.view").waitForNonExistence(timeout: 5))
        picture.doubleTap()
        XCTAssertTrue(wait("picture.view", 10).exists, "tapped twice, it opens: \(element("book.page").value ?? "")")
        wait("picture.close").tap()
        XCTAssertTrue(element("picture.view").waitForNonExistence(timeout: 5))
        XCTAssertEqual(element("book.page").label, page, "and the page has not turned")
        // A trackpad or a mouse has no finger to tap with.
        if pad, XCUIDevice.shared.supportsPointerInteraction {
            // The pointer comes back to the page a moment after the picture has gone.
            sleep(1)
            picture.doubleClick()
            XCTAssertTrue(wait("picture.view", 10).exists, "two clicks open it: \(element("book.page").value ?? "")")
            wait("picture.close").tap()
            XCTAssertTrue(element("picture.view").waitForNonExistence(timeout: 5))
            XCTAssertEqual(element("book.page").label, page)
        }
        // At the page's edge a tap on it is a turn.
        let at = picture.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: min(at.maxX - 6, app.frame.width * 0.95), dy: at.midY)).tap()
        let turned = expectation(for: NSPredicate(format: "label != %@", page), evaluatedWith: element("book.page"))
        XCTAssertEqual(XCTWaiter.wait(for: [turned], timeout: 5), .completed, "a tap at the edge turns the page")
        sleep(1)
        XCTAssertFalse(element("picture.view").exists)
    }

    /// Two taps in quick succession are two pages, though the first is still turning.
    func testQuickTapsTurnEveryPage() throws {
        try XCTSkipIf(pad, "its sections are too short for two pages more")
        launch()
        openBookPage()
        openReader()
        if element("book.close").exists { tapAt(0.5, 0.3); sleep(1) }
        XCTAssertTrue(element("book.page").label.hasPrefix("Page 3 "), element("book.page").label)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).doubleTap()
        let both = expectation(for: NSPredicate(format: "label BEGINSWITH 'Page 5 '"), evaluatedWith: element("book.page"))
        XCTAssertEqual(XCTWaiter.wait(for: [both], timeout: 8), .completed, "\(element("book.page").label) \(element("book.page").value ?? "")")
    }

    /// From one file of the book to the next the page slides like any other, and letting go halfway
    /// puts it back.
    func testPagesSlideAcrossASectionEdge() {
        launch()
        openBookPage()
        openReader()
        if element("book.close").exists { tapAt(0.5, 0.3); sleep(1) }
        func page() -> String { element("book.page").label }
        func onLast() -> Bool {
            let numbers = page().split(separator: " ").compactMap { Int($0) }
            return numbers.count == 2 && numbers[0] == numbers[1]
        }
        for _ in 0..<20 where !onLast() { pageForward() }
        XCTAssertTrue(onLast())
        let last = page()
        // At once, with no picture there yet: letting go still leaves everything as it was.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.4)), withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(2)
        XCTAssertEqual(page(), last, "no picture, no turn")
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].exists)
        // The page over the edge is pictured in the quiet after a turn.
        sleep(6)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.4)), withVelocity: .slow, thenHoldForDuration: 0.5)
        sleep(2)
        XCTAssertEqual(page(), last, "let go of too early, the page goes back")
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].exists)
        pageForward()
        snap("six-46-across-the-edge")
        waitForBookPage("Part 3")
        XCTAssertTrue((element("book.page").value as? String ?? "").contains("slid=1>2"), "it slid")
        XCTAssertTrue(page().hasPrefix("Page 1 "))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4)))
        waitForBookPage("Part 2")
        XCTAssertEqual(page(), last, "back on the page before, not the section's start")
        XCTAssertTrue((element("book.page").value as? String ?? "").contains("slid=2>1"))
        snap("six-47-back-across")
    }

    /// With the whole book at once on, reading in a later part and switching it off stays in that part, and
    /// the place kept is the one read, not the part the book opened in.
    func testSwitchingOffWholeBookStaysInThePart() {
        executionTimeAllowance = 280
        launch(["-readerWholeBook"])
        openBookPage()
        openReader()
        showBookControls()
        wait("book.contents").tap()
        wait("contents.nav-2").tap()
        waitForBookPage("Part 3")
        let looking = app.buttons.matching(NSPredicate(format: "identifier == 'ask.back' AND label == 'Back to Your Page'")).firstMatch
        if pad {
            // The part is over before enough of it is read to count, so it is said outright.
            wait("ask.stay").tap()
            XCTAssertTrue(looking.waitForNonExistence(timeout: 5), "Part 3 is the place")
            pageForward()
        } else {
            // Read on until the look has become the place, and no further: past the last page is the end's card.
            // A notice says so for a moment, and then the way back is to the part left.
            for _ in 0..<12 where looking.exists { pageForward() }
            XCTAssertEqual(wait("ask.back").label, "Back to Part 2", "reading on makes Part 3 the place")
        }
        showBookControls()
        wait("book.settings").tap()
        wait("settings.mode")
        let area: XCUIElement = app.popovers.firstMatch.exists ? app.popovers.firstMatch : app
        for _ in 0..<14 where !element("settings.resetReader").exists { area.swipeUp() }
        area.swipeUp()
        let whole = app.switches["Whole book at once"]
        XCTAssertTrue(whole.waitForExistence(timeout: 5))
        bringClear(whole)
        holdSwitchOff(whole)
        XCTAssertEqual(whole.value as? String, "0", "the switch itself is off")
        closeReaderSettings()
        waitForBookPage("Part 3")
        let others = app.webViews.descendants(matching: .any)["Part 2"]
        XCTAssertTrue(others.waitForNonExistence(timeout: 10), "one part at a time now, and it is the one being read")
        snap("six-49-whole-book-off")
        showBookControls()
        wait("book.close").tap()
        wait("bookdetail.goto").tap()
        XCTAssertTrue(wait("contents.nav-2", 10).isSelected, "the place kept is in Part 3, not the opening part")
    }

    /// The story is over before the file is: turning into the thanks brings up the end.
    func testTheEndComesWhereTheStoryEnds() {
        launch(["-splitBook", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        for _ in 0..<25 where !element("afterword.offer").exists {
            pageForward()
            waitForBookPage() // the next section takes a while on a slow machine
        }
        XCTAssertTrue(wait("afterword.offer").exists, "turning past the story's last page offers it")
        XCTAssertTrue(element("book.page").label.hasPrefix("Page 1 "), "at once, not after the thanks: \(element("book.page").label)")
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 3"].exists, "on the thanks' first page")
        assertSepia(under: element("afterword.offer"), "the end card")
        snap("six-43-story-end")
        XCTAssertTrue(element("end.close").exists)
        pageForward()
        XCTAssertTrue(element("afterword.offer").waitForNonExistence(timeout: 4), "reading the thanks puts it away")
        showBookControls()
        wait("book.prev").tap()
        sleep(1)
        waitForBookPage()
        sleep(1)
        XCTAssertFalse(element("afterword.offer").exists, "and it is offered once")
    }

    /// Over a book, only settings that do something there.
    func testReadingSettingsForABook() {
        launch()
        openBookPage()
        openReader()
        showBookControls()
        wait("book.settings").tap()
        wait("settings.mode")
        wait("settings.larger").tap()
        XCTAssertEqual(wait("settings.fontSize").label, "Text size 20", "the size comes first, with two buttons")
        sleep(1)
        snap("six-45a-larger-text")
        // On iPad they are in a popover, which a swipe on the page behind it closes.
        let area: XCUIElement = app.popovers.firstMatch.exists ? app.popovers.firstMatch : app
        for _ in 0..<14 where !element("settings.resetReader").exists { area.swipeUp() }
        area.swipeUp()
        XCTAssertTrue(app.switches["Whole book at once"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["Mark read when going to the next chapter"].exists)
        XCTAssertFalse(app.switches["Copy button in the reader"].exists)
        snap("six-45-book-settings")
    }

    // MARK: Notifications

    /// A tap leads to the answer: a conversation on the book's page, a question where it was asked.
    func testANotificationOpensItsAnswer() {
        launch(["-answerTapped", "talk"])
        XCTAssertTrue(wait("ask.answer.0", 30).exists, "the conversation opens")
        snap("six-30-tapped-talk")
        wait("ask.done").tap()
        XCTAssertTrue(wait("bookdetail.title").exists, "over the book's page")
        app.terminate()
        launch(["-answerTapped", "ask"])
        XCTAssertTrue(wait("ask.item.0", 40).exists, "the question and its answer open")
        snap("six-31-tapped-ask")
        wait("ask.done").tap()
        XCTAssertTrue(wait("book.page").exists, "over the page being read")
    }

    // MARK: All of them

    func testEverySheetStaysSepia() {
        launch(["-readerTheme", "sepia"])
        openBookPage()
        openReader()
        pick("book.ask", "Ask")
        checkSepia("Ask", done: "ask.done")
        pick("book.timeline", "Timeline")
        checkSepia("Timeline", done: "timeline.done")
        pick("book.theories", "My Theories")
        checkSepia("My Theories", done: "theories.done")
    }

    func testOfflineSaysSo() {
        launch(["-aiState", "offline"])
        openBookPage()
        XCTAssertFalse(element("bookdetail.timeline").exists)
        scrollTo("bookdetail.ask").tap()
        // With what was asked before, if there is any here; without, why there is nothing.
        if element("ask.offline").waitForExistence(timeout: 10) {
            XCTAssertTrue(first("ask.item.").exists, "what is kept on the device is there")
        } else {
            XCTAssertTrue(wait("ask.failed").label.contains("Can't connect"))
        }
        snap("six-24-ask-offline")
        wait("ask.done").tap()
        scrollTo("bookdetail.theories").tap()
        let field = wait("theories.field")
        field.tap()
        field.typeText("Kept for later")
        wait("theories.send").tap()
        XCTAssertTrue(text(containing: "Saved on this device").waitForExistence(timeout: 5), "a guess isn't lost")
        snap("six-25-theory-offline")
    }

    func testSwitchedOffIsGoneEverywhere() {
        launch(["-aiBooks", "-aiOff", "ask,talk,theories,timeline,before,libraryAsk,wordPractice"])
        openBookPage()
        sleep(2)
        for gone in ["ask", "theories", "timeline"] { XCTAssertFalse(element("bookdetail.\(gone)").exists, "\(gone) is off") }
        openReader()
        openMenu()
        XCTAssertTrue(menuItem("book.find", "Find in Book").waitForExistence(timeout: 4))
        for (id, title) in [("book.ask", "Ask"), ("book.theories", "My Theories"), ("book.timeline", "Timeline")] {
            XCTAssertFalse(menuItem(id, title).exists, "\(title) is off")
        }
        snap("six-26-menu-off")
        tapAt(0.5, 0.8)
        sleep(1)
        showBookControls()
        wait("book.close").tap()
        sleep(1)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(wait("shelf.tools.search", 10).exists)
        wait("shelf.tools.search").tap()
        wait("find.field").typeText("map")
        sleep(1)
        XCTAssertFalse(element("find.ask").exists, "only the passages")
        wait("find.done").tap()
        XCTAssertTrue(element("find.field").waitForNonExistence(timeout: 5))
        tab("Settings").tap()
        scrollTo("settings.wordbank").tap()
        wait("wordbank.kind")
        sleep(1)
        XCTAssertFalse(element("wordbank.practice").exists)
    }
}
