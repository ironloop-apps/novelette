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

    func testChapterClosesByDrag() throws {
        try XCTSkipUnless(swipeDownCloses, "before iOS 18 the reader closes with its close button only")
        let ways: [(name: String, arguments: [String])] = [("slide", []), ("curl", ["-readerTurn", "curl"]), ("instant", ["-readerTurn", "none"]),
                                                           ("right to left", ["-readerRTL"]), ("scroll", ["-readerMode", "scroll"])]
        for way in ways {
            launch(way.arguments)
            openFirstNovel()
            for side in sides {
                turn(side)
                let named = "\(way.name), \(side == .portrait ? "portrait" : "landscape")"
                let page = way.name == "scroll" ? "reader.scroll" : "reader.state"
                openChapter(page)
                // Let go of early, it springs back; sideways it is a page turn.
                drag(to: CGVector(dx: 0.5, dy: 0.36), hold: 0.4)
                sleep(1)
                XCTAssertTrue(element(page).exists, "let go of early the page stays: \(named)")
                if way.name != "scroll" {
                    let before = readerState
                    let forward = way.name != "right to left"
                    drag(from: CGVector(dx: forward ? 0.8 : 0.2, dy: 0.4), to: CGVector(dx: forward ? 0.2 : 0.8, dy: 0.45), slow: false)
                    sleep(2)
                    XCTAssertTrue(element(page).exists, "a page turn doesn't close: \(named)")
                    XCTAssertNotEqual(readerState, before, "a sideways drag turns the page: \(named)")
                }
                let kept = way.name == "scroll" ? "" : readerState
                drag()
                XCTAssertTrue(element(page).waitForNonExistence(timeout: 5), "a slow drag down closes: \(named) | app: \(perf)")
                XCTAssertTrue(waitHittable(wait("novel.read")), "the novel shows again: \(named)")
                openChapter(page)
                if way.name != "scroll" { XCTAssertEqual(readerState, kept, "the place was kept: \(named)") }
                drag(slow: false)
                XCTAssertTrue(element(page).waitForNonExistence(timeout: 5), "a quick drag down closes: \(named) | app: \(perf)")
                XCTAssertTrue(waitHittable(wait("novel.read")), "the novel shows again: \(named)")
            }
            turn(.portrait)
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
            // Between the title and its buttons.
            let bar = app.navigationBars.firstMatch.frame
            drag(from: CGVector(dx: 0.3, dy: bar.midY / app.frame.height), to: CGVector(dx: 0.32, dy: 0.75))
            XCTAssertTrue(text.waitForNonExistence(timeout: 5), "from the bar it closes | app: \(perf)")
            XCTAssertTrue(waitHittable(wait("novel.read")))
        }
    }

    func testBookClosesByDrag() throws {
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
                }
            }
            turn(.portrait)
            app.terminate()
        }
    }
}
