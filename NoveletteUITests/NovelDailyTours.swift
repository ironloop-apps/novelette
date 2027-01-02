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
        // Near the start of a line, where the short last line of a paragraph has words too. Between
        // two paragraphs there is none to hold: then a little lower.
        var height: CGFloat = 0.42
        for y: CGFloat in [0.42, 0.44, 0.46] where !element("lookup.save").exists {
            height = y
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: y)).press(forDuration: 1)
            _ = element("lookup.save").waitForExistence(timeout: 4)
        }
        XCTAssertTrue(element("lookup.save").exists, "the definition opens")
        sleep(1)
        snap("day-01-held-word")
        XCTAssertTrue(element("lookup.copy").exists && element("lookup.share").exists, "the words can be taken along")
        if UIDevice.current.userInterfaceIdiom == .pad {
            let card = app.popovers.firstMatch
            XCTAssertTrue(card.exists, "beside the word")
            XCTAssertFalse(card.frame.contains(CGPoint(x: app.frame.width * 0.25, y: app.frame.height * height)), "and not over it")
            XCTAssertTrue(element("lookup.system").exists, "the system's dictionary is one tap on")
        }
        wait("lookup.save").tap()
        closeDefinition()
        XCTAssertTrue(element("lookup.save").waitForNonExistence(timeout: 4))
        XCTAssertEqual(readerState, before, "the page has not turned")
        XCTAssertFalse(element("reader.close").exists, "nor have the controls come up")
        // Held and dragged on: the words up to there, and still no page turn.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: height))
            .press(forDuration: 1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: height + 0.06)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(wait("lookup.phrase", 6).exists, "several words are taken together")
        snap("day-02-held-words")
        closeDefinition()
        XCTAssertEqual(readerState, before)
    }

    private func closeDefinition() {
        if UIDevice.current.userInterfaceIdiom == .pad { dismissPopover() } else { app.navigationBars["Definition"].buttons["Done"].tap() }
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

    /// A chapter the source won't give: why is said, and there is a way past it, from the page before
    /// and from the chapter itself.
    func testABrokenChapter() {
        launch(["-brokenChapter", "4"])
        openChapter()
        for _ in 0..<30 where !onLastPage { tapAt(0.95, 0.5); usleep(500_000) }
        tapAt(0.95, 0.5)
        XCTAssertTrue(wait("reader.trouble.reason", 8).label.contains("empty chapter"), "the server's reason, in plain words")
        XCTAssertTrue(element("reader.trouble.original").exists || element("reader.trouble.retry").exists)
        snap("day-05-trouble")
        wait("reader.trouble.skip").tap()
        waitForState(containing: "n-ember-c5 page 1 ", timeout: 8)
        XCTAssertFalse(element("reader.trouble").exists)
        // Back to it: the same, said over the page still on show.
        showControls()
        wait("reader.prev").tap()
        XCTAssertTrue(wait("reader.trouble.reason", 8).exists)
        wait("reader.trouble.close").tap()
        wait("reader.close").tap()
        // Opened by itself.
        scrollTo("chapter.n-ember-c4").tap()
        XCTAssertTrue(wait("reader.retry", 8).exists)
        XCTAssertTrue(element("reader.skip").exists)
        XCTAssertTrue(app.staticTexts["Not loaded"].exists, "no page number where there is no page")
        snap("day-06-broken-chapter")
        wait("reader.next").tap()
        waitForState(containing: "n-ember-c5", timeout: 8)
    }

    func testFetchAgain() {
        launch()
        openChapter()
        let before = readerState
        showControls()
        wait("reader.more").tap()
        let again = menuItem("reader.fetchAgain", "Fetch Chapter Again")
        XCTAssertTrue(again.waitForExistence(timeout: 4))
        XCTAssertTrue(menuItem("reader.original", "Open Original Page").exists)
        snap("day-07-reader-menu")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "nothing is typed here")
        again.tap()
        XCTAssertTrue(app.staticTexts["The source has the same text"].waitForExistence(timeout: 6))
        XCTAssertEqual(readerState, before, "the place is kept")
    }

    private var onLastPage: Bool {
        let n = readerState.split(separator: " ").compactMap { Int($0) }
        return n.count == 2 && n[0] == n[1]
    }

    // MARK: On this device

    /// The next five unread are on the device without being asked for, and only those.
    func testKeepTheNextFive() {
        launch()
        openFirstNovel()
        wait("novel.more").tap()
        let keep = app.buttons["Keep Next 5 on This Device"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Server Auto-Download"].firstMatch.exists, "the server's own is another switch")
        snap("day-08-keep-menu")
        keep.tap()
        XCTAssertTrue(wait("notice.text", 5).label.contains("next 5 unread"), "it says what will happen")
        XCTAssertFalse(app.alerts.firstMatch.exists, "without asking for a tap")
        let row = scrollTo("chapter.n-ember-c4")
        let here = expectation(for: NSPredicate(format: "label CONTAINS[c] 'downloaded'"), evaluatedWith: row)
        XCTAssertEqual(XCTWaiter.wait(for: [here], timeout: 10), .completed, row.label)
        snap("day-09-kept")
    }

    /// Read yesterday, and in a tunnel now: the chapter opens, and so do the next few.
    func testReadLatelyOpensOffline() {
        let suite = "recent-\(UUID().uuidString.prefix(8))"
        launch(["-storeSuite", suite])
        openFirstNovel()
        scrollTo("chapter.n-ember-c9").swipeLeft()
        let download = app.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 3))
        download.tap()
        sleep(2)
        app.navigationBars.buttons.firstMatch.tap()
        openChapter()
        sleep(4) // the ones after it are fetched meanwhile
        app.terminate()
        launch(["-storeSuite", suite, "-chaptersOffline"])
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c3", timeout: 8)
        for next in ["c4", "c5", "c6"] {
            showControls()
            wait("reader.next").tap()
            waitForState(containing: "n-ember-\(next)", timeout: 6)
        }
        showControls()
        wait("reader.next").tap()
        XCTAssertTrue(wait("reader.trouble.reason", 8).label.contains("offline"), "beyond those, why not is said")
        snap("day-10-offline-end")
        // Not into the next missing one, but to the next that is here; the place stays.
        let there = wait("reader.trouble.held")
        XCTAssertTrue(there.label.contains("9"), there.label)
        there.tap()
        waitForState(containing: "n-ember-c9", timeout: 6)
        XCTAssertTrue(wait("ask.back", 5).label.contains("6"), "only looked at, until read on from")
        showControls()
        wait("reader.chapters").tap()
        XCTAssertTrue(wait("reader.chapter.n-ember-c9", 8).exists)
        XCTAssertTrue(app.descendants(matching: .any)["Downloaded"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["Opens offline"].firstMatch.waitForExistence(timeout: 5), "those read lately are marked too")
        snap("day-10b-chapters-offline")
        wait("chapters.done").tap()
    }

    /// A downloaded chapter's picture is there without a connection.
    func testDownloadedPicturesOffline() {
        let suite = "pictures-\(UUID().uuidString.prefix(8))"
        launch(["-storeSuite", suite, "-chapterPicture"])
        openFirstNovel()
        wait("novel.more").tap()
        let menu = app.buttons["Download"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.tap()
        let choice = app.buttons["Next 10 Chapters"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 3))
        choice.tap()
        sleep(6)
        app.terminate()
        launch(["-storeSuite", suite, "-chapterPicture", "-chaptersOffline"])
        openFirstNovel()
        wait("novel.read").tap()
        waitForState(containing: "n-ember-c", timeout: 8)
        sleep(1)
        snap("day-20-picture-offline")
    }

    /// History as it was last time, when the app starts without a connection.
    func testHistoryWithoutAConnection() {
        let suite = "history-\(UUID().uuidString.prefix(8))"
        launch(["-storeSuite", suite])
        tab("History").tap()
        wait("history.resume.n-ember")
        sleep(1)
        app.terminate()
        launch(["-storeSuite", suite, "-historyOffline"])
        // An iPad opens where it was left. Another tap on History there goes on reading.
        if UIDevice.current.userInterfaceIdiom != .pad { tab("History").tap() }
        XCTAssertTrue(wait("history.resume.n-ember", 8).exists)
        snap("day-11-history-offline")
    }

    /// Before a trip: several novels in one go, with one summary.
    func testDownloadSeveralNovels() {
        launch()
        wait("library.novel.n-ember")
        startSelecting()
        element("library.novel.n-ember").tap()
        element("library.novel.n-tide").tap()
        wait("library.bulk.actions").tap()
        let menu = menuItem(nil, "Download to This Device")
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        snap("day-14-bulk-menu")
        menu.tap()
        menuItem(nil, "Next 10 Chapters of Each").tap()
        let ask = app.alerts.matching(NSPredicate(format: "label CONTAINS '20 chapters of 2 novels'")).firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "one summary for both")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Keep Novelette open'")).firstMatch.exists, "and what it takes")
        snap("day-15-bulk-summary")
        ask.buttons["Download"].tap()
        XCTAssertTrue(waitHittable(wait("library.more", 5)))
    }

    // MARK: Marking several

    /// Drawn down the checkmarks, one stroke selects a run of chapters; marked, it can be taken back.
    func testDragSelectsAndUndo() {
        launch()
        openFirstNovel()
        scrollTo("novel.select").tap()
        app.swipeUp()
        let top = wait("chapter.n-ember-c18"), low = wait("chapter.n-ember-c14")
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: top.frame.minX + 34, dy: top.frame.midY))
        let to = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: top.frame.minX + 34, dy: low.frame.midY))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.staticTexts["5 selected"].waitForExistence(timeout: 3), "five rows in one stroke")
        snap("day-17-drag-select")
        wait("novel.selection.mark").tap()
        app.buttons["Mark Read"].firstMatch.tap()
        XCTAssertTrue(wait("notice.text", 5).label.contains("5 chapters marked read"))
        snap("day-18-marked-undo")
        XCTAssertTrue(element("chapter.n-ember-c16").label.contains("read"))
        wait("notice.undo").tap()
        let back = expectation(for: NSPredicate(format: "NOT label CONTAINS ', read'"), evaluatedWith: element("chapter.n-ember-c16"))
        XCTAssertEqual(XCTWaiter.wait(for: [back], timeout: 4), .completed, element("chapter.n-ember-c16").label)
    }

    // MARK: Turning quickly

    /// With Curl too, a second tap during a turn is a second page.
    func testCurlKeepsQuickTaps() {
        launch(["-readerTurn", "curl"])
        openChapter()
        let start = page(1)
        waitForState(containing: start)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).doubleTap()
        waitForState(containing: page(3))
        snap("day-22-curl-two-taps")
    }

    // MARK: Dropping a novel

    func testRemoveOffersTheDownloadsToo() {
        launch()
        openFirstNovel()
        wait("novel.library").tap()
        XCTAssertTrue(app.buttons["Remove from Library"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Remove and Delete Downloads"].exists, "nothing is downloaded")
        tapAt(0.5, 0.95)
        scrollTo("novel.select").tap()
        app.swipeUp()
        wait("chapter.n-ember-c18").tap()
        wait("novel.selection.download").tap()
        app.buttons["Download"].firstMatch.tap()
        sleep(3)
        for _ in 0..<6 where !(element("novel.library").exists && element("novel.library").isHittable) { app.swipeDown() }
        wait("novel.library").tap()
        XCTAssertTrue(app.buttons["Remove and Delete Downloads"].waitForExistence(timeout: 3))
        snap("day-23-remove-with-downloads")
    }

    // MARK: New to the server

    /// Its chapter list comes by itself, without pulling.
    func testChapterListArrives() {
        launch(["-lateChapterList", "14"])
        openFirstNovel()
        XCTAssertTrue(wait("novel.awaitingList", 6).exists)
        XCTAssertFalse(app.staticTexts["0 chapters"].exists)
        XCTAssertFalse(element("novel.select").exists, "nothing to select yet")
        snap("day-21-awaiting-list")
        XCTAssertTrue(app.staticTexts["24 chapters"].waitForExistence(timeout: 25), "the list came")
        XCTAssertFalse(element("novel.awaitingList").exists)
    }

    // MARK: Moving to another source

    /// What didn't come along is said before the sheet goes.
    func testMigrateSaysWhatWasLost() {
        launch(["-migrateLoss"])
        openFirstNovel()
        moveToTheOtherSource()
        XCTAssertTrue(app.alerts["Moved"].waitForExistence(timeout: 5))
        snap("day-19-moved")
        app.alerts["Moved"].buttons.firstMatch.tap()
        XCTAssertTrue(element("migrate.n-ember-qp").waitForNonExistence(timeout: 8), "the sheet closes")
    }

    private func moveToTheOtherSource() {
        wait("novel.more").tap()
        let migrate = app.buttons.matching(NSPredicate(format: "identifier == 'novel.migrate' OR label == 'Migrate Source'")).firstMatch
        for _ in 0..<4 where !(migrate.exists && migrate.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.15)))
        }
        migrate.tap()
        wait("migrate.n-ember-qp").tap()
        XCTAssertTrue(app.alerts.buttons["Migrate"].waitForExistence(timeout: 3))
        app.alerts.buttons["Migrate"].tap()
    }

    /// A downloaded chapter is fetched from the new source when asked for. Downloaded from the menu,
    /// at the top of the page: after selecting further down, the menu stalls (see MenuStallTours).
    func testMigrateDownloadsAgain() {
        launch()
        openFirstNovel()
        wait("novel.more").tap()
        let menu = app.buttons["Download"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        menu.tap()
        let next = app.buttons["Next 10 Chapters"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 3))
        next.tap()
        sleep(6)
        moveToTheOtherSource()
        let again = app.alerts["Moved"].buttons["Download Them Again"]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        snap("day-24-download-again")
        again.tap()
        XCTAssertTrue(element("migrate.n-ember-qp").waitForNonExistence(timeout: 8), "the sheet closes")
        let row = scrollTo("chapter.n-ember-qp-c4")
        let here = expectation(for: NSPredicate(format: "label CONTAINS[c] 'downloaded'"), evaluatedWith: row)
        XCTAssertEqual(XCTWaiter.wait(for: [here], timeout: 10), .completed, row.label)
        snap("day-25-downloaded-again")
    }

    // MARK: Looking at another chapter

    /// A later chapter is a look: the way back stays, and nothing in between counts as read.
    func testLookingAtALaterChapter() {
        launch()
        openChapter()
        showControls()
        wait("reader.chapters").tap()
        scrollTo("reader.chapter.n-ember-c9").tap()
        waitForState(containing: "n-ember-c9", timeout: 8)
        XCTAssertTrue(wait("ask.back", 5).label.contains("Ch. 3"), element("ask.back").label)
        let number = app.staticTexts.matching(identifier: "reader.pageNumber").allElementsBoundByIndex.first { app.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        XCTAssertNotNil(number, "the page number is under the text")
        if let number {
            for id in ["ask.back", "ask.stay"] {
                // The label is as wide as the page; the number is in its middle.
                XCTAssertFalse(element(id).frame.intersects(number.frame.insetBy(dx: number.frame.width / 2 - 25, dy: 0)), "\(id) leaves the page number free")
            }
        }
        snap("day-16-look")
        // On by the button: still a look.
        showControls()
        wait("reader.next").tap()
        waitForState(containing: "n-ember-c10", timeout: 8)
        wait("ask.back").tap()
        waitForState(containing: "n-ember-c3", timeout: 8)
        XCTAssertTrue(element("ask.back").waitForNonExistence(timeout: 4))
        showControls()
        wait("reader.close").tap()
        wait("novel.title")
        XCTAssertTrue(wait("novel.read").label.contains("3"), "Continue is where it was: \(element("novel.read").label)")
    }

    // MARK: Updates

    /// From Updates straight into the next chapter; or read elsewhere, marked with a swipe and taken back.
    func testUpdatesQuickActions() {
        launch()
        tab("Updates").tap()
        wait("updates.read.n-ember").tap()
        waitForState(containing: "n-ember-c3", timeout: 10)
        showControls()
        wait("reader.close").tap()
        let row = wait("updates.n-ember")
        sleep(1)
        row.swipeLeft()
        snap("day-12-updates-swipe")
        app.buttons["Mark Read"].firstMatch.tap()
        XCTAssertTrue(wait("notice.text", 6).label.contains("marked read"))
        XCTAssertTrue(element("updates.read.n-ember").waitForNonExistence(timeout: 4), "nothing left to read there")
        snap("day-13-updates-marked")
        wait("notice.undo").tap()
        XCTAssertTrue(wait("updates.read.n-ember", 5).exists, "taken back")
        row.swipeLeft()
        app.buttons["Download"].firstMatch.tap()
        XCTAssertTrue(wait("notice.text", 6).label.contains("queued"))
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

    /// Words looked for in the chapter, in both modes: the page goes to them, and the place stays.
    func testFindInAChapter() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "keyboards are for the iPad")
        for mode in ["paged", "scroll"] {
            launch(["-readerMode", mode])
            openFirstNovel()
            wait("novel.read").tap()
            wait("reader.anchor", 10)
            sleep(2)
            if element("reader.close").exists { tapAt(0.5, 0.3); sleep(1) }
            let place = element("reader.anchor").label
            pressFind { app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch.exists }
            sleep(1)
            app.typeText("burn only what")
            sleep(2)
            snap("day-20-find-\(mode)")
            XCTAssertNotEqual(element("reader.anchor").label, place, "\(mode): the page went to the words")
            // A tap on the page puts the bar away and turns nothing.
            let found = element("reader.anchor").label
            tapAt(0.9, 0.4)
            sleep(2)
            XCTAssertEqual(element("reader.anchor").label, found, "\(mode): the tap only closed the bar")
            snap("day-21-found-\(mode)")
            wait("ask.back", 5).tap()
            sleep(2)
            XCTAssertEqual(element("reader.anchor").label, place, "\(mode): back to the reader's page")
            // Left while looking: it opens where one reads.
            pressFind { app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch.exists }
            sleep(1)
            app.typeText("burn only what")
            sleep(2)
            tapAt(0.9, 0.4)
            sleep(1)
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(element("reader.anchor").waitForNonExistence(timeout: 5), "\(mode): the page has the keys again")
            wait("novel.read").tap()
            wait("reader.anchor", 10)
            sleep(2)
            XCTAssertEqual(element("reader.anchor").label, place, "\(mode): the place stayed")
            app.terminate()
        }
    }

    /// On to the next chapter with the Find bar open: the last one's words are not looked for in it.
    func testFindLeftOpenIntoTheNextChapter() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "keyboards are for the iPad")
        launch(["-readerMode", "scroll", "-shortNext"])
        openFirstNovel()
        wait("novel.read").tap()
        let text = wait("reader.scroll")
        sleep(2)
        if element("reader.close").exists { tapAt(0.5, 0.3); sleep(1) }
        pressFind { app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch.exists }
        sleep(1)
        app.typeText("burn only what")
        sleep(2)
        let next = element("reader.nextAtEnd")
        // The keyboard covers the chapter's end: put away, with the bar still open.
        for key in ["Hide keyboard", "Dismiss"] where app.keyboards.buttons[key].exists {
            app.keyboards.buttons[key].tap()
            break
        }
        sleep(1)
        for _ in 0..<40 where !(next.exists && next.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
                .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)), withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(waitHittable(next, 4), "the chapter ends at a button for the next")
        next.tap()
        // The first tap may only put the bar away.
        sleep(2)
        if next.exists && next.isHittable { next.tap() }
        let loaded = expectation(for: NSPredicate(format: "value CONTAINS 'Chapter 4'"), evaluatedWith: text)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 10), .completed, "the next chapter is there")
        XCTAssertEqual(app.state, .runningForeground)
        snap("day-22-find-next-chapter")
    }

    /// The controls from the keyboard, and the search of the page on show.
    func testKeysReachEverything() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "keyboards are for the iPad")
        launch()
        openFirstNovel()
        pressFind { element("novel.search").exists }
        XCTAssertTrue(wait("novel.search", 5).exists, "the novel's page looks for a chapter | \(perf)")
        wait("novel.search.cancel").tap()
        // The search brought the chapters to the top, and leaving it stays there.
        for _ in 0..<3 where !element("novel.read").exists { app.swipeDown(); sleep(1) }
        wait("novel.read").tap()
        wait("reader.state", 10)
        sleep(1)
        app.typeKey("t", modifierFlags: .command)
        XCTAssertTrue(app.navigationBars["Chapters"].waitForExistence(timeout: 5))
        wait("chapters.done").tap()
        sleep(1)
        let pages = readerState
        for _ in 0..<4 { app.typeKey("+", modifierFlags: .command) }
        sleep(2)
        XCTAssertNotEqual(readerState, pages, "larger text, more pages")
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(wait("settings.mode", 6).exists)
        dismissPopover()
        sleep(1)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(element("reader.state").waitForNonExistence(timeout: 5))
        for number in ["3", "4", "5"] {
            app.typeKey(number, modifierFlags: .command)
            sleep(1)
            let typing = { [app = app!] in
                app.keyboards.firstMatch.exists
                    || app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch.exists
            }
            pressFind(until: typing)
            XCTAssertTrue(typing(),
                          "tab \(number) opens its search | \(perf)")
            app.typeKey(.escape, modifierFlags: [])
            sleep(1)
        }
        // Nothing is left to close: the list and its page stay.
        app.typeKey(.escape, modifierFlags: [])
        sleep(1)
        XCTAssertTrue(element("settings.connection").exists && element("settings.mode").exists, "Escape leaves Settings as it is")
        // The Library is still at the novel's page.
        app.typeKey("1", modifierFlags: .command)
        wait("novel.title")
        app.typeKey("[", modifierFlags: .command)
        wait("library.novel.n-tide")
        app.typeKey("f", modifierFlags: .command)
        sleep(1)
        app.typeText("ember")
        XCTAssertTrue(element("library.novel.n-tide").waitForNonExistence(timeout: 5), "the Library's search has the keys | \(perf)")
    }
}
