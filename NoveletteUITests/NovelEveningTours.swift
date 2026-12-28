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
        let search = openSearch()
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
        field.tap()
        field.typeText("1207")
        XCTAssertTrue(waitHittable(element("chapter.n-quill-c1207"), 5), "a number finds its chapter")
        XCTAssertFalse(element("chapter.n-quill-c1206").exists, "and leaves the others out")
        snap("86-find-chapter")
        wait("novel.search.cancel").tap()
        XCTAssertTrue(waitHittable(element("novel.findChapter"), 4), "Cancel brings the whole list back")
        wait("novel.findChapter").tap()
        wait("novel.search").tap()
        element("novel.search").typeText("zzz")
        XCTAssertTrue(app.staticTexts["No chapters found for “zzz”."].waitForExistence(timeout: 4), "nothing found is said")
        XCTAssertTrue(waitHittable(app.staticTexts["No chapters found for “zzz”."], 3), "in sight, not behind the keyboard")
        snap("86b-find-nothing")
    }

    /// The next ten come at a tap and say so; thousands ask first.
    func testDownloadAheadAndAll() {
        launch(["-largeLibrary"])
        tab("Browse").tap()
        let search = openSearch()
        search.typeText("quill\n")
        wait("result.n-quill").tap()
        XCTAssertTrue(app.staticTexts["3,000 chapters"].waitForExistence(timeout: 20))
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
        XCTAssertTrue(wait("notice.text", 5).label.contains("10 chapters"), "it says how many")
        snap("87-queued")
        choose("All Chapters")
        XCTAssertTrue(app.alerts.buttons["Download"].waitForExistence(timeout: 4), "a large download asks first")
        snap("88-large-download")
        app.alerts.buttons["Cancel"].tap()
    }

    /// Scrolling to the end of a chapter ends at a button for the next, in the page's own colours.
    private func scrollOn(_ theme: String, _ shot: String) {
        launch(["-readerMode", "scroll", "-readerTheme", theme])
        openFirstNovel()
        wait("novel.read").tap()
        let text = wait("reader.scroll")
        let next = element("reader.nextAtEnd")
        for _ in 0..<30 where !(next.exists && next.isHittable) { text.swipeUp(velocity: .fast) }
        XCTAssertTrue(waitHittable(next, 4), "the chapter ends at a button for the next")
        XCTAssertTrue(next.label.contains("Chapter 4"), "it says which: \(next.label)")
        sleep(1)
        snap(shot)
        if theme == "sepia", let image = picture(shot) {
            let white = whiteShare(of: image, from: next.frame.minY / app.frame.height, to: next.frame.maxY / app.frame.height)
            XCTAssertLessThan(white, 0.05, "the button is in the page's colours")
        }
        next.tap()
        let loaded = expectation(for: NSPredicate(format: "value CONTAINS 'Chapter 4'"), evaluatedWith: text)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 5), .completed, "and opens it")
        XCTAssertFalse(element("reader.close").exists, "without the controls coming up")
    }
    func testScrollOnInSepia() { scrollOn("sepia", "89-scroll-next-sepia") }
    func testScrollOnInDark() { scrollOn("dark", "90-scroll-next-dark") }

    /// A new-chapter notification tapped while reading: the reader closes and that novel is there.
    func testNotificationWhileReading() {
        launch(["-novelTapped", "n-tide"])
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3", timeout: 8)
        XCTAssertTrue(element("reader.state").waitForNonExistence(timeout: 25), "the reader makes way")
        let title = app.staticTexts.matching(NSPredicate(format: "identifier == 'novel.title' AND label == 'Tidewright'")).firstMatch
        XCTAssertTrue(waitHittable(title, 6), "the page of the novel tapped is in view")
        snap("91-notification-while-reading")
    }

    /// A book opened over a chapter (a notification about it) leaves the chapter alive: when the book is
    /// closed its arrows still go.
    func testAChapterGoesOnAfterABookOpenedOverIt() {
        executionTimeAllowance = 280
        launch(["-answerTappedOverChapter", "ask"])
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3", timeout: 8)
        XCTAssertTrue(wait("ask.item.0", 60).exists, "the book opens over the chapter with the answer")
        wait("ask.done", 20).tap()
        if !element("book.close").exists { tapAt(0.5, 0.3) }
        wait("book.close").tap()
        XCTAssertTrue(element("book.page").waitForNonExistence(timeout: 10), "the book is closed")
        waitForState(containing: "n-ember-c3", timeout: 10)
        showControls()
        wait("reader.prev").tap()
        waitForState(containing: "n-ember-c2", timeout: 10)
        snap("92b-chapter-after-book")
    }

    /// Deleting a novel's downloads asks, also from a swipe all the way across.
    func testDeletingDownloadsAsks() {
        launch()
        openFirstNovel()
        wait("novel.more").tap()
        let menu = app.buttons["Download"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.tap()
        let next = app.buttons["Next 10 Chapters"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 3))
        next.tap()
        tab("Settings").tap()
        scrollTo("settings.downloads").tap()
        let row = wait("downloads.novel.n-ember", 10)
        row.swipeLeft(velocity: .fast)
        if !app.alerts.firstMatch.waitForExistence(timeout: 2) { app.buttons["Delete"].firstMatch.tap() }
        XCTAssertTrue(app.alerts.buttons["Delete"].waitForExistence(timeout: 3), "it asks first")
        snap("92-delete-downloads")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(element("downloads.novel.n-ember").waitForExistence(timeout: 3), "Cancel keeps them")
        row.swipeLeft(velocity: .fast)
        if !app.alerts.firstMatch.waitForExistence(timeout: 2) { app.buttons["Delete"].firstMatch.tap() }
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(element("downloads.novel.n-ember").waitForNonExistence(timeout: 5), "Delete deletes them")
    }
}
