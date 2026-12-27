import XCTest

/// Small moments of a book: the notes in its margin, its end, a question, what to read next and a jump
/// in time. Runs on iPhone and iPad.
final class MomentTours: ScreenshotTests {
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

    // MARK: Margin notes

    private var marks: XCUIElementQuery { app.webViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Note on '")) }

    /// The first mark on the page being shown, not on the pages beside it.
    private func markOnPage() -> XCUIElement? {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            for i in 0..<marks.count {
                let mark = marks.element(boundBy: i)
                if mark.exists, app.frame.contains(CGPoint(x: mark.frame.midX, y: mark.frame.midY)) { return mark }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return nil
    }

    private func closeNote() {
        if app.popovers.firstMatch.exists { dismissPopover() } else { wait("note.close").tap() }
        XCTAssertTrue(element("note.card").waitForNonExistence(timeout: 5))
    }

    /// A dot in the margin, the note behind it, and the page exactly as it was without them.
    func testMarginNotes() throws {
        launch(["-castDemo", "-marginNotes", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        let page = element("book.page").label
        let mark = try XCTUnwrap(markOnPage(), "a mark beside a line: \(element("book.page").value ?? "")")
        XCTAssertEqual(element("book.page").label, page, "the notes add no page")
        sleep(1)
        snap("margin-01-marks-sepia")
        mark.tap()
        XCTAssertTrue(wait("note.card", 6).exists, "a tap on the mark opens the note")
        XCTAssertFalse(element("note.text").label.isEmpty)
        XCTAssertEqual(app.popovers.firstMatch.exists, pad, "beside the mark on iPad, a low sheet on iPhone")
        XCTAssertEqual(element("book.page").label, page, "and does not turn the page")
        sleep(1)
        snap("margin-02-note")
        let hidden = element("note.anchor").label
        wait("note.hide").tap()
        XCTAssertTrue(element("note.card").waitForNonExistence(timeout: 5))
        sleep(1)
        XCTAssertFalse(app.webViews.buttons["Note on \(hidden)"].exists, "a hidden note takes its mark along")
        snap("margin-03-hidden")
        // A tap beside the text turns the page as ever.
        tapAt(0.9, 0.93)
        sleep(2)
        XCTAssertNotEqual(element("book.page").label, page, "the page still turns")
    }

    /// The mark answers the finger, not the page turn: with every way of turning, and on iPad with two
    /// pages side by side, where it stands at the very edge.
    func testMarginNotesAnswerWithEveryTurn() throws {
        for (turn, wide) in [("slide", pad), ("curl", false), ("curl", pad), ("none", false)] {
            XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
            launch(["-castDemo", "-marginNotes", "-readerTheme", "sepia", "-readerTurn", turn])
            openBookPage()
            openReader()
            sleep(1)
            let place = "\(turn)\(wide ? ", two pages" : "")", page = element("book.page").label
            let mark = try XCTUnwrap(markOnPage(), "a mark: \(place)")
            mark.tap()
            XCTAssertTrue(wait("note.card", 6).exists, "a tap on the mark opens the note: \(place)")
            XCTAssertEqual(element("book.page").label, page, "and does not turn the page: \(place)")
            sleep(1)
            if turn == "curl" { snap("margin-07-curl\(wide ? "-two-pages" : "")") }
            closeNote()
            XCTAssertEqual(element("book.page").label, page, "nor does closing it: \(place)")
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }

    func testMarginNotesInTheDarkAndSwitchedOff() throws {
        launch(["-castDemo", "-marginNotes", "-readerTheme", "dark"])
        openBookPage()
        openReader()
        let mark = try XCTUnwrap(markOnPage())
        snap("margin-04-marks-dark")
        mark.tap()
        wait("note.card", 6)
        sleep(1)
        snap("margin-05-note-dark")
        closeNote()

        showBookControls()
        wait("book.settings").tap()
        wait("settings.mode")
        let area: XCUIElement = app.popovers.firstMatch.exists ? app.popovers.firstMatch : app
        for _ in 0..<14 where !(element("settings.marginNotes").exists && element("settings.marginNotes").isHittable) { area.swipeUp() }
        let row = wait("settings.marginNotes")
        let inner = row.switches.firstMatch
        if inner.exists { inner.tap() } else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap() }
        sleep(1)
        snap("margin-06-switch")
        if app.popovers.firstMatch.exists { dismissPopover() } else { wait("settings.done").tap() }
        sleep(2)
        XCTAssertEqual(marks.count, 0, "switched off, there are none")
    }

    // MARK: The end

    private func pageForward() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4)))
        usleep(900_000)
    }

    private func readToTheEnd() {
        openReader()
        showBookControls()
        wait("book.contents").tap()
        wait("contents.nav-2").tap()
        waitForBookPage("Part 3")
        for _ in 0..<25 where !element("end.finish").exists { pageForward() }
        wait("end.finish")
    }

    /// Finished on the last page: one screen with the ending, the clues, and the next volume, each
    /// passage a way there and back.
    func testTheEndOfABook() {
        launch(["-aiBooks", "-readerTheme", "sepia"])
        openBookPage()
        readToTheEnd()
        sleep(1)
        snap("end-01-card")
        wait("end.finish").tap()
        wait("brief.part.0", 25)
        sleep(1)
        snap("end-02-ending")
        assertSepia(under: app.navigationBars["After the Last Page"], "the last screen")
        scrollTo("ending.hint.1.0")
        XCTAssertTrue(element("ending.hint.1.1").exists, "a hint without a place stays plain")
        element("ending.hint.1.0").tap()
        XCTAssertTrue(wait("ask.back", 25).label.contains("Back to the Ending"), "a hint opens its passage")
        sleep(1)
        snap("end-03-hint-on-the-page")
        wait("ask.back").tap()
        XCTAssertTrue(wait("ending.list", 15).exists, "and back is the last screen again")
        scrollTo("ending.clues")
        sleep(1)
        snap("end-04-clues")
        XCTAssertTrue(scrollTo("clues.all").label.contains("7"), "the others are a tap away")
        element("clues.all").tap()
        XCTAssertTrue(wait("clues.list").exists)
        sleep(1)
        snap("end-05-all-clues")
        element("clue.1.planted").tap()
        XCTAssertTrue(wait("ask.back", 25).exists, "a clue opens where it stood")
        wait("ask.back").tap()
        wait("ending.list", 15)
        XCTAssertTrue(scrollTo("end.next").label.contains("Letters to the Keeper"), "then the next volume")
        scrollTo("next.book.b-4")
        sleep(1)
        snap("end-06-next")
        scrollTo("end.next").tap()
        XCTAssertTrue(element("ending.list").waitForNonExistence(timeout: 5))
        waitForBookPage(timeout: 60)
    }

    /// A book's highlights are in its Contents, as they stand in it, and a tap looks at one.
    func testHighlightsInContents() {
        launch(["-savedPassages", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        let page = element("book.page").label
        for side: UIDeviceOrientation in pad ? [.portrait, .landscapeLeft] : [.portrait] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            showBookControls()
            wait("book.contents").tap()
            wait("contents.kind").buttons["Highlights"].tap()
            let first = wait("contents.highlight.the bells of the lower town"), second = wait("contents.highlight.a cold teacup")
            XCTAssertLessThan(first.frame.minY, second.frame.minY, "as they stand in the book, not as they were saved")
            sleep(1)
            snap("highlights-01-contents-\(side == .portrait ? "p" : "l")")
            assertSepia(under: app.navigationBars["Contents"], "the highlights")
            wait("contents.done").tap()
            sleep(1)
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        showBookControls()
        wait("book.contents").tap()
        wait("contents.kind").buttons["Highlights"].tap()
        wait("contents.highlight.a cold teacup").tap()
        wait("ask.back", 20)
        waitForBookPage("Part 3")
        sleep(1)
        snap("highlights-02-on-the-page")
        wait("ask.back").tap()
        waitForBookPage("Part 2")
        XCTAssertEqual(element("book.page").label, page, "the place is where it was")
    }

    /// Saved words and highlights under their titles, and searched; one from a web novel opens its chapter.
    func testSavedByTitle() {
        launch(["-savedPassages"])
        tab("Settings").tap()
        scrollTo("settings.wordbank").tap()
        wait("wordbank.entry.smoking", 10)
        wait("wordbank.kind").buttons["Highlights"].tap()
        wait("wordbank.entry.a cold teacup")
        let groups = app.descendants(matching: .any).matching(identifier: "wordbank.group").allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(groups, ["The Ember Cartographer", "Notes from a Lighthouse"], "one saved by an older version is with its novel")
        XCTAssertTrue(element("wordbank.entry.the ink had not yet stopped smoking").label.contains("can't be opened"))
        for side: UIDeviceOrientation in pad ? [.portrait, .landscapeLeft] : [.portrait] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            snap("wordbank-01-by-title-\(side == .portrait ? "p" : "l")")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        // By its name: beside it on an iPad is the search in Settings.
        let field = openSearch("Words, Titles")
        field.typeText("lighthouse bells")
        XCTAssertTrue(element("wordbank.entry.a cold teacup").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("wordbank.entry.the bells of the lower town").exists, "by its words and its title")
        sleep(1)
        snap("wordbank-02-search")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 16) + "enjoy\n")
        wait("wordbank.entry.Wren had learned to enjoy it.").tap()
        waitForState(containing: "n-ember-c1")
        sleep(1)
        XCTAssertFalse(readerState.contains("page 1 "), "at the passage, not at the chapter's start: \(readerState)")
        XCTAssertTrue(wait("ask.back", 10).label.contains("Back to Ch. 3"), "only looked at: \(element("ask.back").label)")
        snap("wordbank-03-in-the-novel")
        element("ask.back").tap()
        waitForState(containing: "n-ember-c3", timeout: 10)
        XCTAssertTrue(element("ask.back").waitForNonExistence(timeout: 5), "back where it was being read")
    }

    /// What another device highlighted is in the list, with its note; one the book's new file doesn't have
    /// says so. Deleted here, it stays away.
    func testHighlightsFromAnotherDevice() {
        launch(["-savedPassages", "-savedElsewhere"])
        tab("Settings").tap()
        scrollTo("settings.wordbank").tap()
        wait("wordbank.kind").buttons["Highlights"].tap()
        let noted = wait("wordbank.entry.the streets were still on fire", 15)
        XCTAssertTrue(noted.label.contains("Written on the phone"), noted.label)
        XCTAssertTrue(wait("wordbank.entry.a line the new file left out").label.contains("can't be opened"))
        XCTAssertTrue(element("wordbank.entry.a cold teacup").exists, "beside those saved here")
        for side: UIDeviceOrientation in pad ? [.portrait, .landscapeLeft] : [.portrait] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            snap("saved-elsewhere-\(side == .portrait ? "p" : "l")")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        noted.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        app.buttons["Delete"].tap()
        XCTAssertTrue(noted.waitForNonExistence(timeout: 5))
        sleep(4)
        XCTAssertFalse(noted.exists, "it doesn't come back with the next look at the server")
    }

    /// A long press on a highlight: shared, copied, noted, gone to or deleted. The note is on its row.
    func testNoteOnAHighlight() {
        launch(["-savedPassages"])
        tab("Settings").tap()
        scrollTo("settings.wordbank").tap()
        wait("wordbank.kind").buttons["Highlights"].tap()
        let row = wait("wordbank.entry.a cold teacup")
        row.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Add Note"].waitForExistence(timeout: 5))
        for item in ["Go to Page", "Share", "Copy", "Delete"] { XCTAssertTrue(app.buttons[item].exists, item) }
        sleep(1)
        snap("note-01-menu")
        app.buttons["Add Note"].tap()
        let field = wait("highlight.note")
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { sleep(1); field.tap() }
        field.typeText("Whose cup is it?")
        sleep(1)
        snap("note-02-sheet")
        wait("highlight.done").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(wait("wordbank.entry.a cold teacup").label.contains("Whose cup is it?"), "on its row")
        sleep(1)
        snap("note-03-row")
        element("wordbank.entry.the ink had not yet stopped smoking").press(forDuration: 1)
        XCTAssertTrue(app.buttons["Add Note"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Go to Page"].exists, "its page wasn't kept")
    }

    /// The volume between isn't in the library: found, chosen, and its copies asked for. Nothing is
    /// downloaded before one of them is picked.
    func testGetTheNextVolume() {
        launch(["-aiBooks", "-seriesGap", "-readerTheme", "sepia"])
        openBookPage()
        readToTheEnd()
        wait("end.finish").tap()
        wait("brief.part.0", 25)
        XCTAssertTrue(scrollTo("end.next.get").label.contains("Get Book 2"))
        XCTAssertTrue(scrollTo("end.next").label.contains("Read Book 3 Anyway"), "and the one that is here still opens")
        sleep(1)
        snap("volume-01-offer")
        scrollTo("end.next.get", up: true).tap()
        wait("volume.book.301", 20)
        XCTAssertFalse(element("volume.book.300").exists, "that one is here")
        XCTAssertFalse(element("volume.book.303").exists, "another author's")
        sleep(1)
        snap("volume-02-which-one")
        element("volume.book.301").tap()
        wait("getsheet.get", 15)
        XCTAssertFalse(element("getsheet.more").exists, "it was asked for, not suggested")
        element("getsheet.get").tap()
        wait("get.candidate.c3", 20)
        sleep(1)
        snap("volume-03-copies")
    }

    /// A server that knows which book the volume is: straight to it, and the others a tap away.
    func testTheNextVolumeDirectly() {
        launch(["-aiBooks", "-seriesGap", "-seriesPool", "-readerTheme", "sepia"])
        openBookPage()
        readToTheEnd()
        wait("end.finish").tap()
        wait("brief.part.0", 25)
        scrollTo("end.next.get").tap()
        wait("getsheet.get", 20)
        XCTAssertTrue(app.navigationBars["What the Fog Kept"].exists)
        sleep(1)
        snap("volume-04-directly")
        wait("getsheet.others").tap()
        XCTAssertTrue(wait("volume.book.302", 20).exists, "if it isn't that one")
    }

    /// From a finished book's page, in the dark; theories turned out, and a book without clues says nothing of them.
    func testTheEndFromTheBooksPage() {
        launch(["-readerTheme", "dark"])
        openBookPage("b-2")
        scrollTo("bookdetail.afterword").tap()
        wait("brief.part.0", 25)
        XCTAssertTrue(scrollTo("ending.clues").exists)
        XCTAssertTrue(scrollTo("afterword.theories").exists, "and how the guesses did")
        sleep(1)
        snap("end-10-theories-from-page")
        XCTAssertFalse(element("ending.close").exists, "there is no book open to close")
        let clue = scrollTo("clue.0.planted", up: true)
        // It can come to rest under the bar, which then takes the tap.
        if clue.frame.minY < element("brief.done").frame.maxY + 8 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
            sleep(1)
        }
        clue.tap()
        waitForBookPage(timeout: 60)
        XCTAssertTrue(wait("ask.back", 15).exists)
        showBookControls()
        wait("book.close").tap()
        XCTAssertTrue(wait("ending.list", 15).exists, "closing the book leads back to the last screen")
        wait("brief.done").tap()
        app.terminate()
        launch(["-noClues"])
        openBookPage("b-2")
        scrollTo("bookdetail.afterword").tap()
        wait("brief.part.0", 25)
        sleep(2)
        XCTAssertTrue(scrollTo("ending.next").exists)
        XCTAssertFalse(element("ending.clues").exists, "not a word of clues in a book that has none")
        snap("end-11-no-clues")
    }

    // MARK: Ask

    /// One place to ask: what was said before is in it, a way to go on names somebody of this chapter,
    /// and every answer leads to its passages.
    func testAskIsOneConversation() {
        for theme in ["sepia", "dark"] {
            launch(["-castDemo", "-readerTheme", theme])
            openBookPage()
            openReader()
            showBookControls()
            wait("book.more").tap()
            menuItem("book.ask", "Ask").tap()
            XCTAssertTrue(wait("ask.answer.0", 10).exists, "the conversation")
            XCTAssertTrue(wait("ask.answer.1", 10).exists, "and the question asked before there was one")
            let starter = scrollTo("ask.starter.0")
            XCTAssertTrue(starter.label.hasPrefix("What do I know about "), "a way to go on about somebody here: \(starter.label)")
            sleep(1)
            snap("ask-20-\(theme)")
            if theme == "sepia" { assertSepia(under: app.navigationBars["Ask"], "Ask") }
            let question = starter.label
            starter.tap()
            XCTAssertEqual(wait("ask.field").value as? String, question, "ready to send, or to change")
            wait("ask.send").tap()
            XCTAssertTrue(wait("ask.answer.2", 30).exists)
            sleep(1)
            snap("ask-21-answer-\(theme)")
            wait("ask.done").tap()
            app.terminate()
        }
    }

    func testAskInLargeText() {
        launch(["-castDemo", "-readerTheme", "sepia", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        openBookPage()
        scrollTo("bookdetail.ask").tap()
        wait("ask.answer.1", 10)
        sleep(1)
        snap("ask-22-large-text")
    }

    // MARK: What to read, and where it was

    private func showBooks() {
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
    }

    /// The shelf's title and its button open one sheet: the comparison, a mood, the shelf's picks.
    func testWhatToReadNextIsOneSheet() {
        for look in ["light", "dark"] {
            launch(["-aiBooks"] + (look == "light" ? ["-lightApp"] : []))
            showBooks()
            wait("shelf.next.all", 10).tap()
            wait("mood.chip.0")
            sleep(1)
            snap("next-20-\(look)")
            // The comparison is under the library's picks.
            app.swipeUp()
            wait("next.verdict", 20)
            sleep(1)
            snap("next-20-compared-\(look)")
            // Past the edge of an iPhone.
            scrollTo("mood.chip.1", up: true).tap()
            wait("mood.pick.0", 10)
            sleep(1)
            snap("next-21-mood-\(look)")
            scrollTo("mood.chip.1", up: true).tap()
            app.swipeUp()
            wait("next.verdict", 10)
            wait("next.done").tap()
            openBookPage("b-3")
            // It comes at the foot of the page.
            app.swipeUp()
            wait("before.kind", 30)
            sleep(1)
            snap("next-22-unopened-book-\(look)")
            app.terminate()
        }
    }

    func testAnEarlierVolumeIsOneTapAway() {
        launch(["-aiBooks"])
        openBookPage("b-3")
        scrollTo("bookdetail.story").tap()
        wait("story.volume.b-1", 10)
        sleep(1)
        snap("next-23-earlier-books")
    }

    func testOneSearchOverTheLibrary() {
        launch(["-aiBooks"])
        showBooks()
        wait("shelf.tools.search", 10).tap()
        let field = wait("find.field")
        field.tap()
        field.typeText("map")
        XCTAssertTrue(wait("find.ask").label.contains("map"), "the words can be asked")
        field.typeText("\n")
        wait("find.result.0", 10)
        XCTAssertTrue(element("find.ask").exists, "over the passages found")
        sleep(1)
        snap("search-20-passages")
        element("find.ask").tap()
        wait("library.ask.answer", 30)
        sleep(1)
        snap("search-21-answer")
    }

    // MARK: A jump in time

    /// A chapter that opens elsewhere in time says so at the foot, once, and leads to the Timeline.
    func testAChapterThatOpensElsewhereInTime() {
        for theme in ["sepia", "dark"] {
            launch(["-readerTheme", theme])
            openBookPage()
            openReader()
            if element("book.close").exists { tapAt(0.5, 0.3); sleep(1) }
            // On iPad the saved place is far enough in to know already.
            if !element("book.opening").waitForExistence(timeout: 6) { tapAt(0.92, 0.5) }
            let line = wait("book.opening", 30)
            XCTAssertTrue(line.label.contains("winter of the fire"), line.label)
            sleep(1)
            snap("time-01-line-\(theme)")
            line.tap()
            XCTAssertTrue(wait("timeline.here", 10).exists, "it leads to the Timeline")
            sleep(1)
            snap("time-02-timeline-\(theme)")
            wait("timeline.done").tap()
            XCTAssertTrue(element("timeline.done").waitForNonExistence(timeout: 5))
            sleep(1)
            let page = element("book.page").label
            tapAt(0.92, 0.5)
            XCTAssertTrue(element("book.opening").waitForNonExistence(timeout: 5), "it goes with the page")
            XCTAssertNotEqual(element("book.page").label, page, "and the page turned")
            app.terminate()
        }
    }

    func testNoLineWithTheTimelineOff() {
        launch(["-aiOff", "timeline"])
        openBookPage()
        openReader()
        if element("book.close").exists { tapAt(0.5, 0.3); sleep(1) }
        tapAt(0.92, 0.5)
        sleep(8)
        XCTAssertFalse(element("book.opening").exists)
    }
}
