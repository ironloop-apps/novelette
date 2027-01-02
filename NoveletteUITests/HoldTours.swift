import XCTest

/// A word held for shorter and longer: the page turns, or the word is marked, never both.
final class HoldTours: ScreenshotTests {
    private var page: String { element("book.page").label }
    private var define: XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Define")).firstMatch }

    func testHeldInABookSlide() { holds("slide", []) }
    func testHeldInABookCurl() { holds("curl", ["-readerTurn", "curl"]) }
    func testHeldInABookInstant() { holds("instant", ["-readerTurn", "none"]) }

    /// A link near the edge is followed, however slow the tap, and the page isn't turned as well.
    func testLinkNearTheEdge() {
        executionTimeAllowance = 600
        var ends: [String] = []
        for held in [0.05, 0.3, 0.36, 0.42] {
            launch(["-bookLinks"])
            wait("library.shelf", 10)
            app.segmentedControls.buttons["Books"].tap()
            scrollTo("book.b-1").tap()
            wait("bookdetail.read").tap()
            waitForBookPage(timeout: 60)
            sleep(1)
            if element("book.close").exists { tapAt(0.5, 0.5); sleep(1) }
            let before = page
            // Where a tap turns the page, but still on the words: an iPad's margins are wider.
            app.coordinate(withNormalizedOffset: CGVector(dx: UIDevice.current.userInterfaceIdiom == .pad ? 0.78 : 0.85, dy: 0.42)).press(forDuration: held)
            sleep(3)
            print("LINK \(held): \(before) -> \(page)")
            XCTAssertTrue(page.hasPrefix("Page 1 "), "\(held): the link is followed, and nothing turned after it: \(page)")
            ends.append(page)
            if held != 0.05 { snap("link-\(Int(held * 100))") }
        }
        XCTAssertEqual(Set(ends).count, 1, "each ends on the same page: \(ends)")
    }

    /// Held where nothing is written, no menu comes up with nothing marked.
    func testHoldingEmptySpace() {
        launch([])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        sleep(1)
        if element("book.close").exists { tapAt(0.5, 0.5); sleep(1) }
        // The last page of the part: a few lines, and nothing under them.
        for _ in 0..<12 where !page.isEmpty {
            let parts = page.split(separator: " ")
            guard parts.count >= 4, parts[1] != parts[3] else { break }
            tapAt(0.92, 0.5)
            sleep(1)
        }
        for held in [0.7, 1.2] {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: held)
            usleep(1_300_000)
            snap("hold-empty-\(Int(held * 10))")
            for left in ["Copy", "Select All", "Select", "Look Up"] {
                XCTAssertFalse(app.menuItems[left].exists, "\(held): \(left) with nothing marked")
            }
            guard define.exists else { continue }
            define.tap()
            sleep(2)
            snap("hold-empty-\(Int(held * 10))-word")
            return XCTFail("\(held): a menu for words that can't be seen")
        }
    }

    private func holds(_ name: String, _ arguments: [String]) {
        executionTimeAllowance = 600
        launch(arguments)
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        sleep(1)
        if element("book.close").exists { tapAt(0.5, 0.5); sleep(1) }
        var wrong: [String] = [], marked = 0
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let start = page, parts = start.split(separator: " ")
        XCTAssertTrue(parts.count >= 4 && parts[1] != parts[3], "a page full of words: \(start)")
        for (i, held) in [0.05, 0.3, 0.35, 0.4, 0.45, 0.48, 0.5, 0.52, 0.55, 0.6, 0.65, 0.7, 0.8, 1.2].enumerated() {
            // Both sides turn forward: always back to the full page, as under the last lines no word is touched.
            for _ in 0..<3 where page != start { swipeBack() }
            XCTAssertEqual(page, start, "\(held): held on the full page")
            let before = page
            // On the words (wide margins on the iPad) and outside the middle, where a tap shows the bars.
            let right = pad ? 0.78 : 0.85, left = pad ? 0.22 : 0.12
            app.coordinate(withNormalizedOffset: CGVector(dx: i % 2 == 0 ? right : left, dy: 0.42)).press(forDuration: held)
            usleep(1_300_000)
            let turned = page != before, chosen = define.exists
            print("HOLD \(name) \(held): turned=\(turned) marked=\(chosen) \(before) -> \(page)")
            if turned && chosen { wrong.append("\(held): turned and marked") }
            if held < 0.1 && !turned { wrong.append("\(held): a tap turns the page") }
            if held >= 0.55 && turned { wrong.append("\(held): held, and the page turned") }
            if turned && held > 0.4 || held == 0.7 { snap("hold-\(name)-\(Int(held * 100))") }
            if chosen { marked += 1 }
            // A tap with words marked only clears them.
            if !turned { tapAt(0.5, 0.42); usleep(900_000); if element("book.close").exists { tapAt(0.5, 0.42); usleep(900_000) } }
        }
        XCTAssertGreaterThan(marked, 1, "holding marks a word")
        XCTAssertEqual(wrong, [])
    }

    private func swipeBack() {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4)))
        usleep(1_300_000)
    }
}
