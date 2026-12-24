import XCTest

/// An evening with web novels: reading on, a long chapter list, and what the Library says after.
final class NovelEveningTours: ScreenshotTests {
    private func cover(_ novel: String, says text: String, file: StaticString = #filePath, line: UInt = #line) {
        let cover = element("library.novel.\(novel)")
        let said = expectation(for: NSPredicate(format: "label CONTAINS %@", text), evaluatedWith: cover)
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 6), .completed, "the cover says \(cover.label), not \(text)", file: file, line: line)
    }

    /// Reading a chapter to its end takes one off the cover, and Continue Reading goes on from there.
    func testLibraryFollowsReading() {
        launch()
        wait("library.novel.n-ember")
        cover("n-ember", says: "3 unread")
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3")
        showControls()
        wait("reader.next").tap()
        waitForState(containing: "n-ember-c4")
        showControls()
        wait("reader.close").tap()
        wait("novel.title")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        cover("n-ember", says: "2 unread")
        snap("80-library-after-reading")
        element("library.novel.n-ember").press(forDuration: 1.0)
        let resume = app.buttons["Continue Reading"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 3), "the long-press menu offers Continue Reading")
        resume.tap()
        waitForState(containing: "n-ember-c4", timeout: 8)
    }

    /// Every chapter marked from the Library: the badge goes at once.
    func testMarkAllFromLibrary() {
        launch()
        wait("library.novel.n-ember").press(forDuration: 1.0)
        let mark = app.buttons["Mark All"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 3))
        mark.tap()
        let read = app.buttons["Read"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 3))
        read.tap()
        let cover = element("library.novel.n-ember")
        let gone = expectation(for: NSPredicate(format: "NOT label CONTAINS 'unread'"), evaluatedWith: cover)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "the badge goes: \(cover.label)")
    }

    /// The source is asked for new chapters, the page says so, and what it found is there.
    func testCheckForNewChapters() {
        launch()
        openFirstNovel()
        XCTAssertTrue(app.staticTexts["24 chapters"].waitForExistence(timeout: 5))
        wait("novel.more").tap()
        let item = app.buttons["Check for New Chapters"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.tap()
        wait("novel.check", 4)
        snap("81-checking-source")
        XCTAssertTrue(app.staticTexts["25 chapters"].waitForExistence(timeout: 10), "the chapter found is listed")
        let said = expectation(for: NSPredicate(format: "label CONTAINS '1 new chapter'"), evaluatedWith: element("novel.check"))
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 4), .completed, "the bar says what was found")
        snap("82-source-checked")
        XCTAssertTrue(element("novel.check").waitForNonExistence(timeout: 8), "and clears itself")
    }

    /// A chapter that couldn't be downloaded is marked in the list and counted on the Settings tab.
    func testFailedDownloadShows() {
        launch(["-lostChapter"])
        openFirstNovel()
        let row = scrollTo("chapter.n-ember-c17")
        row.swipeLeft()
        let download = app.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 3))
        download.tap()
        let said = expectation(for: NSPredicate(format: "label CONTAINS 'download failed'"), evaluatedWith: row)
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 6), .completed, "the row says so: \(row.label)")
        snap("83-download-failed-row")
        tab("Settings").tap()
        scrollTo("settings.downloads").tap()
        XCTAssertTrue(app.buttons["Retry Failed"].waitForExistence(timeout: 4), "it can be tried again")
        snap("84-download-failed")
    }
}
