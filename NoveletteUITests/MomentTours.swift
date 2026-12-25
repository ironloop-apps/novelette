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
}
