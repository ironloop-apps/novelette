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

    /// Three thousand chapters: one tap to the one being read, and any other by its number or title.
    func testFindChapterInLongList() {
        launch(["-largeLibrary"])
        tab("Browse").tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("quill\n")
        wait("result.n-quill").tap()
        XCTAssertTrue(app.staticTexts["3,000 chapters"].waitForExistence(timeout: 20))
        wait("novel.goToCurrent").tap()
        XCTAssertTrue(waitHittable(element("chapter.n-quill-c3"), 5), "the chapter being read is in view")
        snap("85-current-chapter")
        for _ in 0..<3 { app.swipeUp() }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        wait("result.n-quill").tap()
        wait("novel.findChapter").tap()
        let field = wait("novel.search")
        field.typeText("1207")
        XCTAssertTrue(waitHittable(element("chapter.n-quill-c1207"), 5), "a number finds its chapter")
        XCTAssertFalse(element("chapter.n-quill-c1206").exists, "and leaves the others out")
        snap("86-find-chapter")
        wait("novel.search.cancel").tap()
        XCTAssertTrue(waitHittable(element("novel.findChapter"), 4), "Cancel brings the whole list back")
        wait("novel.findChapter").tap()
        wait("novel.search").typeText("zzz")
        XCTAssertTrue(app.staticTexts["No chapters found for “zzz”."].waitForExistence(timeout: 4), "nothing found is said")
    }

    /// The next ten come at a tap and say so; thousands ask first.
    func testDownloadAheadAndAll() {
        launch(["-largeLibrary"])
        openFirstNovel()
        func choose(_ item: String) {
            wait("novel.more").tap()
            let menu = app.buttons["Download"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 3))
            menu.tap()
            let choice = app.buttons[item].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 3), "the Download menu has \(item)")
            choice.tap()
        }
        choose("Next 10 Chapters")
        XCTAssertTrue(app.staticTexts["10 chapters queued"].waitForExistence(timeout: 3), "the bar says how many")
        snap("87-queued")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tab("Browse").tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("quill\n")
        wait("result.n-quill").tap()
        XCTAssertTrue(app.staticTexts["3,000 chapters"].waitForExistence(timeout: 20))
        choose("All Chapters")
        XCTAssertTrue(app.alerts["Download 3000 chapters?"].waitForExistence(timeout: 4), "a large download asks first")
        snap("88-large-download")
        app.alerts.buttons["Cancel"].tap()
    }
}
