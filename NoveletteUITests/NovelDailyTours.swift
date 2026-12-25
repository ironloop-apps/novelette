import XCTest

/// What a daily reader of web novels meets: a word to look up, a slow or broken chapter, getting
/// back to the page after iOS closed the app.
final class NovelDailyTours: ScreenshotTests {
    private func openChapter() {
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3")
        if element("reader.close").exists { tapAt(0.5, 0.3); sleep(1) }
    }

    // MARK: Looking a word up

    /// Hold a word for its definition; saved, it is in Words with the novel's name.
    func testHoldAWord() {
        launch()
        openChapter()
        let before = readerState
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.42)).press(forDuration: 1)
        XCTAssertTrue(wait("lookup.save", 6).exists, "the definition opens")
        sleep(1)
        snap("day-01-held-word")
        wait("lookup.save").tap()
        app.navigationBars["Definition"].buttons["Done"].tap()
        XCTAssertTrue(element("lookup.save").waitForNonExistence(timeout: 4))
        XCTAssertEqual(readerState, before, "the page has not turned")
        XCTAssertFalse(element("reader.close").exists, "nor have the controls come up")
        // Held and dragged on: the words up to there, and still no page turn.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.42))
            .press(forDuration: 1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.42)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(wait("lookup.phrase", 6).exists, "several words are taken together")
        snap("day-02-held-words")
        app.navigationBars["Definition"].buttons["Done"].tap()
        XCTAssertEqual(readerState, before)
    }

    // MARK: A slow or broken chapter

    /// The next chapter takes its time: the page says so, and the taps made meanwhile are not pages
    /// turned once it is there.
    func testWaitingForTheNextChapter() {
        launch(["-slowChapter", "4"])
        openChapter()
        for _ in 0..<30 where !readerState.contains("c3") || !onLastPage { tapAt(0.95, 0.5); usleep(500_000) }
        XCTAssertTrue(onLastPage, readerState)
        for _ in 0..<4 { tapAt(0.95, 0.5) }
        XCTAssertTrue(wait("reader.waiting", 3).label.contains("next chapter"), "it says what it waits for")
        snap("day-04-waiting")
        let slow = expectation(for: NSPredicate(format: "label CONTAINS 'still trying'"), evaluatedWith: element("reader.waiting"))
        XCTAssertEqual(XCTWaiter.wait(for: [slow], timeout: 10), .completed, "and after a while that the source is slow")
        waitForState(containing: "n-ember-c4 page 1 ", timeout: 40)
        sleep(2)
        XCTAssertTrue(readerState.contains("n-ember-c4 page 1 "), "one page, not five: \(readerState)")
        XCTAssertFalse(element("reader.waiting").exists)
    }

    private var onLastPage: Bool {
        let n = readerState.split(separator: " ").compactMap { Int($0) }
        return n.count == 2 && n[0] == n[1]
    }

    func testDefineWhileScrolling() {
        launch(["-readerMode", "scroll"])
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.scroll", 10)
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.42)).press(forDuration: 1.2)
        let define = app.menuItems["Define"].firstMatch
        XCTAssertTrue(define.waitForExistence(timeout: 4) || app.buttons["Define"].firstMatch.exists, "Define is in the menu")
        snap("day-03-scroll-menu")
        (define.exists ? define : app.buttons["Define"].firstMatch).tap()
        XCTAssertTrue(wait("lookup.save", 6).exists)
    }
}
