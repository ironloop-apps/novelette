import XCTest

/// Dragging the page down closes the reader: chapters and books, every way of turning pages, the
/// controls hidden, and (iPad) upright and on its side. As a finger does it: slowly, not only flung.
final class ReaderCloseTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var sides: [UIDeviceOrientation] { pad ? [.portrait, .landscapeLeft] : [.portrait] }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func turn(_ side: UIDeviceOrientation) {
        guard pad else { return }
        XCUIDevice.shared.orientation = side
        sleep(2)
    }

    /// `slow`: a finger that takes its time. Held at the end, so distance alone counts, not speed.
    private func drag(from: CGVector = CGVector(dx: 0.5, dy: 0.3), to: CGVector = CGVector(dx: 0.52, dy: 0.85),
                      slow: Bool = true, hold: TimeInterval = 0) {
        app.coordinate(withNormalizedOffset: from)
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: to),
                   withVelocity: slow ? XCUIGestureVelocity(rawValue: 350) : .fast, thenHoldForDuration: hold)
    }

    /// Into the log, whose drag closed it. A slow one took the page along with the finger, the system's
    /// (`bySystem`) or the reader's own (`followed`).
    private func closed(_ named: String, slow: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let ways = perf.components(separatedBy: "; ").filter { $0.hasPrefix("close.") }
        let how = ways.joined(separator: ", ")
        XCTContext.runActivity(named: "closed: \(named), \(slow ? "slow" : "quick"): \(how)") { _ in }
        if slow { XCTAssertTrue(ways.contains { $0.hasPrefix("close.bySystem=1") || $0.hasPrefix("close.followed=1") }, "the page went with the finger: \(named): \(how)", file: file, line: line) }
    }

    /// The bare page: whatever was tapped to get here has gone.
    private func bare(_ close: String) {
        if element(close).exists { tapAt(0.5, 0.5) }
        XCTAssertTrue(element(close).waitForNonExistence(timeout: 4), "the page is bare")
    }

    private func openChapter(_ page: String) {
        wait("novel.read").tap()
        wait(page)
        sleep(1)
        bare("reader.close")
    }

    func testChapterClosesByDragSlide() throws { try chapterCloses("slide", []) }
    func testChapterClosesByDragCurl() throws { try chapterCloses("curl", ["-readerTurn", "curl"]) }
    func testChapterClosesByDragInstant() throws { try chapterCloses("instant", ["-readerTurn", "none"]) }
    func testChapterClosesByDragRightToLeft() throws { try chapterCloses("right to left", ["-readerRTL"]) }
    func testChapterClosesByDragScroll() throws { try chapterCloses("scroll", ["-readerMode", "scroll"]) }

    private func chapterCloses(_ name: String, _ arguments: [String]) throws {
        executionTimeAllowance = 420
        try XCTSkipUnless(swipeDownCloses, "before iOS 18 the reader closes with its close button only")
        launch(arguments)
        openFirstNovel()
        for side in sides {
            turn(side)
            let named = "\(name), \(side == .portrait ? "portrait" : "landscape")"
            let page = name == "scroll" ? "reader.scroll" : "reader.state"
            openChapter(page)
            // Let go of early, it springs back; sideways it is a page turn.
            drag(to: CGVector(dx: 0.5, dy: 0.36), hold: 0.4)
            sleep(1)
            XCTAssertTrue(element(page).exists, "let go of early the page stays: \(named)")
            if name != "scroll" {
                let before = readerState
                let forward = name != "right to left"
                drag(from: CGVector(dx: forward ? 0.8 : 0.2, dy: 0.4), to: CGVector(dx: forward ? 0.2 : 0.8, dy: 0.45), slow: false)
                sleep(2)
                XCTAssertTrue(element(page).exists, "a page turn doesn't close: \(named)")
                XCTAssertNotEqual(readerState, before, "a sideways drag turns the page: \(named)")
            }
            let kept = name == "scroll" ? "" : readerState
            drag()
            XCTAssertTrue(element(page).waitForNonExistence(timeout: 5), "a slow drag down closes: \(named) | app: \(perf)")
            XCTAssertTrue(waitHittable(wait("novel.read")), "the novel shows again: \(named)")
            closed(named, slow: true)
            openChapter(page)
            if name != "scroll" { XCTAssertEqual(readerState, kept, "the place was kept: \(named)") }
            drag(slow: false)
            XCTAssertTrue(element(page).waitForNonExistence(timeout: 5), "a quick drag down closes: \(named) | app: \(perf)")
            XCTAssertTrue(waitHittable(wait("novel.read")), "the novel shows again: \(named)")
            closed(named, slow: false)
        }
        turn(.portrait)
        app.terminate()
    }

    /// The page still springs back from a drag let go of early, or a page has only just turned: the next
    /// drag down closes all the same.
    func testADragRightAfterAnotherCloses() throws {
        executionTimeAllowance = 420
        try XCTSkipUnless(swipeDownCloses, "before iOS 18 the reader closes with its close button only")
        for way in ["slide", "curl"] {
            launch(["-readerTurn", way])
            openFirstNovel()
            for first in ["let go of early", "a page turn"] {
                openChapter("reader.state")
                if first == "a page turn" { app.swipeLeft(velocity: .fast) } else { drag(to: CGVector(dx: 0.5, dy: 0.37)) }
                drag()
                XCTAssertTrue(element("reader.state").waitForNonExistence(timeout: 5), "\(way), after \(first) | app: \(perf)")
                XCTAssertTrue(waitHittable(wait("novel.read")))
                closed("\(way), after \(first)", slow: false)
            }
            app.terminate()
        }
    }

    /// Scrolled into the text a drag down scrolls back; from the bar it closes even there.
    func testScrolledChapterClosesFromTheBar() throws {
        try XCTSkipUnless(swipeDownCloses, "before iOS 18 the reader closes with its close button only")
        launch(["-readerMode", "scroll"])
        openFirstNovel()
        for side in sides {
            turn(side)
            openChapter("reader.scroll")
            let text = wait("reader.scroll")
            text.swipeUp()
            text.swipeUp()
            sleep(1)
            drag(to: CGVector(dx: 0.5, dy: 0.45))
            sleep(1)
            XCTAssertTrue(text.exists, "over scrolled text a drag down scrolls")
            showControls()
            wait("reader.close", 3)
            if pad, #available(iOS 26, *) {
                // Here the bar is what the app's window is moved by: the drag would leave it adrift for
                // every tour after this one.
                element("reader.close").tap()
            } else {
                // Between the title and its buttons.
                let bar = app.navigationBars.firstMatch.frame
                drag(from: CGVector(dx: 0.3, dy: bar.midY / app.frame.height), to: CGVector(dx: 0.32, dy: 0.75))
            }
            XCTAssertTrue(text.waitForNonExistence(timeout: 5), "it closes all the same | app: \(perf)")
            XCTAssertTrue(waitHittable(wait("novel.read")))
        }
    }

    func testBookClosesByDrag() throws {
        executionTimeAllowance = 420
        try XCTSkipUnless(swipeDownCloses, "before iOS 18 the reader closes with its close button only")
        for way in ["slide", "curl", "none"] {
            launch(["-readerTurn", way])
            wait("library.novel.n-ember")
            app.segmentedControls.buttons["Books"].tap()
            wait("book.b-1").tap()
            for side in sides {
                turn(side)
                let named = "\(way), \(side == .portrait ? "portrait" : "landscape")"
                for slow in [true, false] {
                    wait("bookdetail.read").tap()
                    let web = wait("book.web", 40)
                    waitForBookPage()
                    bare("book.close")
                    if slow {
                        drag(to: CGVector(dx: 0.5, dy: 0.36), hold: 0.4)
                        sleep(1)
                        XCTAssertTrue(web.exists, "let go of early the page stays: \(named)")
                    }
                    let kept = element("book.page").label
                    drag(slow: slow)
                    XCTAssertTrue(web.waitForNonExistence(timeout: 5), "a \(slow ? "slow" : "quick") drag down closes: \(named), was \(kept) | app: \(perf)")
                    XCTAssertTrue(waitHittable(wait("bookdetail.read")), "the book's page shows again: \(named)")
                    closed("book, \(named)", slow: slow)
                }
            }
            turn(.portrait)
            app.terminate()
        }
    }

    /// The picture on the whole screen has nothing beside it: a drag down, slow or quick, and its button.
    func testPictureClosesByDrag() {
        launch(["-bookPicture"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        wait("book.b-1").tap()
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        if !element("book.close").exists { tapAt(0.5, 0.3) }
        wait("book.contents").tap()
        wait("contents.nav-0").tap()
        waitForBookPage("Part 1")
        if element("book.close").exists { tapAt(0.5, 0.75); sleep(1) }
        let picture = app.webViews.images.firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 10))
        for speed: CGFloat in [300, 1500, 0] {
            picture.press(forDuration: 1.2)
            XCTAssertTrue(wait("picture.view", 10).exists, "held, it opens")
            sleep(1)
            if speed == 0 { wait("picture.close").tap() } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)),
                           withVelocity: XCUIGestureVelocity(rawValue: speed), thenHoldForDuration: 0)
            }
            XCTAssertTrue(element("picture.view").waitForNonExistence(timeout: 5), speed == 0 ? "its button" : "a drag at \(speed)")
            sleep(1)
        }
        guard pad else { return }
        // Looked at closely it stays so when the iPad is turned, and whole it fills the turned screen.
        picture.press(forDuration: 1.2)
        let shown = wait("picture.view", 10)
        sleep(1)
        let whole = shown.frame.width
        shown.doubleTap()
        sleep(1)
        let close = shown.frame
        XCTAssertGreaterThan(close.width, whole * 1.5, "two taps look closer")
        let at = CGPoint(x: (app.frame.midX - close.minX) / close.width, y: (app.frame.midY - close.minY) / close.height)
        turn(.landscapeLeft)
        snap("close-picture-l")
        XCTAssertEqual(shown.frame.width, close.width, accuracy: 4, "turned, it is as close")
        XCTAssertEqual((app.frame.midX - shown.frame.minX) / shown.frame.width, at.x, accuracy: 0.06, "and at the same part of it")
        turn(.portrait)
        XCTAssertEqual(shown.frame.width, close.width, accuracy: 4)
        snap("close-picture-p")
        wait("picture.close").tap()
    }

    /// A mouse or trackpad held down and drawn over the lines selects them: the page stays.
    func testPointerDragSelectsAndDoesNotClose() throws {
        try XCTSkipUnless(pad && XCUIDevice.shared.supportsPointerInteraction, "no pointer here")
        launch([])
        wait("library.novel.n-ember")
        app.segmentedControls.buttons["Books"].tap()
        wait("book.b-1").tap()
        wait("bookdetail.read").tap()
        let web = wait("book.web", 40)
        waitForBookPage()
        bare("book.close")
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3))
        from.click(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        sleep(2)
        XCTAssertTrue(web.exists, "a pointer's drag down doesn't close the book")
        snap("pointer-selects")
        app.terminate()

        launch(["-readerMode", "scroll"])
        openFirstNovel()
        openChapter("reader.scroll")
        from.click(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        sleep(2)
        XCTAssertTrue(element("reader.scroll").exists, "nor a chapter at its top")
        snap("pointer-selects-chapter")
    }
}
