import XCTest

/// Away from the app and back: every page stands as it did, and a book's and a novel's page still close under
/// the finger, dragged down or to the right, from wherever they were opened.
final class ReturnTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func away() {
        XCUIDevice.shared.press(.home)
        // Long enough for the pictures of the app switcher, taken upright and on its side.
        sleep(4)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        sleep(2)
        say("back, laid out while away: " + animationsSaid.components(separatedBy: " ").reduce(into: (out: [String](), take: false)) { all, word in
            if all.take { all.out[all.out.count - 1] += "=" + word; all.take = false } else if word.hasPrefix("away.") { all.out.append(word); all.take = true }
        }.out.joined(separator: " "))
    }

    /// As on a device, the window is turned and narrow for a moment while the app is away (see SwitcherPictures).
    private func start(_ more: [String] = []) { launch(["-switcherPictures"] + more) }

    private func say(_ what: String) { print("TOUR \(String(format: "%.2f", Date().timeIntervalSince1970)) \(what)") }

    private func drag(_ from: CGVector, _ to: CGVector, slow: Bool, hold: TimeInterval = 0) {
        app.coordinate(withNormalizedOffset: from)
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: to),
                   withVelocity: slow ? XCUIGestureVelocity(rawValue: 450) : .fast, thenHoldForDuration: hold)
    }

    private func closes(_ title: String, _ named: String, open: () -> Void) {
        for (way, from, to, slow) in [("down slowly", CGVector(dx: 0.5, dy: 0.3), CGVector(dx: 0.52, dy: 0.8), true),
                                      ("down", CGVector(dx: 0.5, dy: 0.3), CGVector(dx: 0.52, dy: 0.8), false),
                                      // Quick ones sometimes went to the page's scrolling: more than one, and shorter.
                                      ("down again", CGVector(dx: 0.3, dy: 0.25), CGVector(dx: 0.3, dy: 0.6), false),
                                      ("down from the words", CGVector(dx: 0.6, dy: 0.5), CGVector(dx: 0.6, dy: 0.85), false),
                                      ("right", CGVector(dx: 0.02, dy: 0.45), CGVector(dx: 0.8, dy: 0.47), true)] {
            open()
            wait(title, 10)
            sleep(2)
            say("\(named): \(way)")
            drag(from, to, slow: slow)
            let gone = element(title).waitForNonExistence(timeout: 4)
            XCTAssertTrue(gone, "\(named): a drag \(way) closes the page | \(animationsSaid.prefix(500))")
            if !gone { snap("return-stuck-\(named)-\(way)".replacingOccurrences(of: " ", with: "-")); app.navigationBars.buttons.firstMatch.tap() }
            sleep(1)
            XCTAssertFalse(element("reader.state").exists, "\(named): \(way) opened nothing under the finger")
        }
    }

    private func books() {
        wait("library.shelf", 20)
        app.segmentedControls.buttons["Books"].tap()
        wait("shelf.continue", 15)
        sleep(1)
    }

    func testABookFromTheGridCloses() {
        start(["-aiBooks", "-longText"])
        books()
        for named in ["grid", "grid after a return"] {
            if named != "grid" { away() }
            closes("bookdetail.title", named) {
                let cover = element("book.b-1")
                (cover.exists && cover.isHittable ? cover : scrollTo("book.b-1")).tap()
            }
        }
    }

    func testABookFromAShelfCloses() {
        start(["-aiBooks", "-longText"])
        books()
        for named in ["shelf", "shelf after a return"] {
            if named != "shelf" { away() }
            closes("bookdetail.title", named) {
                // It is where it was after the first time: no looking for it again.
                let cover = element("shelf.next.b-4")
                (cover.exists && cover.isHittable ? cover : scrollTo("shelf.next.b-4", up: true)).tap()
            }
        }
    }

    func testABookFromItsMenuCloses() {
        start(["-aiBooks", "-longText"])
        books()
        closes("bookdetail.title", "menu") {
            first("shelf.continue.").press(forDuration: 1.2)
            app.buttons["Book Details"].tap()
        }
    }

    func testANovelCloses() {
        start()
        for named in ["novel", "novel after a return"] {
            if named != "novel" { away() }
            closes("novel.title", named) { wait("library.novel.n-ember", 20).tap() }
        }
    }

    func testANovelFromUpdatesCloses() {
        start()
        wait("library.shelf", 20)
        app.buttons["Updates"].firstMatch.tap()
        closes("novel.title", "updates") { app.staticTexts["The Ember Cartographer"].firstMatch.tap() }
    }

    // MARK: The layout

    private func stands(_ ids: [String], _ named: String) {
        let before = ids.map { wait($0, 10).frame }
        snap("return-\(named)-before")
        for time in 1...2 {
            away()
            snap("return-\(named)-after\(time)")
            for (id, frame) in zip(ids, before) {
                let now = element(id).exists ? element(id).frame : .zero
                XCTAssertEqual(now.minX, frame.minX, accuracy: 2, "\(named): \(id), \(time) | \(animationsSaid.prefix(400))")
                XCTAssertEqual(now.minY, frame.minY, accuracy: 2, "\(named): \(id), \(time)")
                XCTAssertEqual(now.width, frame.width, accuracy: 2, "\(named): \(id), \(time)")
            }
        }
    }

    private func layouts(_ side: UIDeviceOrientation, sidebar: Bool) {
        executionTimeAllowance = 420
        start(["-aiBooks", "-longText", "-app.sidebar", sidebar ? "YES" : "NO"])
        XCUIDevice.shared.orientation = side
        sleep(2)
        let name = "\(side == .portrait ? "p" : "l")\(sidebar ? "-side" : "")"
        wait("library.novel.n-ember", 20)
        stands(["library.shelf", "library.novel.n-ember"], "novels-\(name)")
        openFirstNovel()
        sleep(2)
        stands(["novel.cover", "novel.title", "novel.read", "novel.description"], "novel-\(name)")
        // With the sidebar open the first button up there is the sidebar's own.
        let back = app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch
        (back.exists ? back : app.navigationBars.buttons.firstMatch).tap()
        XCTAssertTrue(element("novel.title").waitForNonExistence(timeout: 5), "back in the Library")
        books()
        stands(["library.shelf", "shelf.continue"], "books-\(name)")
        scrollTo("book.b-1").tap()
        wait("bookdetail.title")
        sleep(2)
        stands(["bookdetail.cover", "bookdetail.title", "bookdetail.read"] + (pad ? ["bookdetail.description"] : []), "book-\(name)")
        XCTAssertTrue(animationsSaid.contains("animations on"), String(animationsSaid.prefix(300)))
    }

    /// What is still animating, for the taps that wait for it.
    private func moving(_ place: String) {
        say("moving, \(place): " + (animationsSaid.components(separatedBy: " || ").last ?? "").prefix(600))
    }

    /// The other tabs, and what lies over them.
    private func others(_ side: UIDeviceOrientation) {
        // The simulator sometimes waits a minute per tap for an animation nobody sees.
        executionTimeAllowance = 900
        start(["-aiBooks", "-castDemo", "-app.sidebar", "NO"])
        let name = side == .portrait ? "p" : "l"
        wait("library.shelf", 20)
        XCUIDevice.shared.orientation = side
        sleep(2)
        moving("library-\(name)")
        tab("Updates").tap()
        stands(["updates.n-ember"], "updates-\(name)")
        moving("updates-\(name)")
        tab("History").tap()
        stands(["history.resume.n-ember"], "history-\(name)")
        moving("history-\(name)")
        tab("Settings").tap()
        stands([pad ? "settings.list" : "settings.connection"], "settings-\(name)")
        moving("settings-\(name)")
        tab("Library").tap()
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state", 20)
        sleep(2)
        tapAt(0.9, 0.5)
        sleep(1)
        let page = readerState
        stands(["reader.state"], "reader-\(name)")
        XCTAssertEqual(readerState, page, "\(name): the reader is on its page")
        if !element("reader.close").exists { tapAt(0.5, 0.5) }
        wait("reader.close").tap()
        XCTAssertTrue(element("reader.state").waitForNonExistence(timeout: 5))
        sleep(1)
        stands(["novel.title", "novel.read"], "novel-read-\(name)")
        app.terminate()

        start(["-aiBooks", "-castDemo", "-app.sidebar", "NO"])
        XCUIDevice.shared.orientation = side
        books()
        first("shelf.continue.").tap()
        waitForBookPage(timeout: 60)
        sleep(2)
        // Every move it made is told there too, and it may put its page back as often as it likes.
        func placeNow() -> String {
            (element("book.page").value as? String ?? "").replacingOccurrences(of: "moves=\\S*", with: "", options: .regularExpression)
        }
        let place = placeNow()
        XCTAssertFalse(place.isEmpty)
        stands(["book.page"], "bookreader-\(name)")
        XCTAssertEqual(placeNow(), place, "\(name): the book is on its page")
        if !element("book.close").exists { tapAt(0.5, 0.4) }
        wait("book.close").tap()
        XCTAssertTrue(element("book.page").waitForNonExistence(timeout: 5))
        sleep(1)
        stands(["library.shelf", "shelf.continue"], "shelf-read-\(name)")
    }

    func testOtherPlacesStandUpright() { others(.portrait) }
    func testOtherPlacesStandOnTheSide() throws { try XCTSkipUnless(pad); others(.landscapeLeft) }

    /// Turned for the app switcher's picture, a list is shorter: one read far down must not be pulled up by it.
    func testAListScrolledFarDownStands() {
        start()
        wait("library.novel.n-ember", 20)
        openFirstNovel()
        sleep(1)
        for _ in 0..<4 { app.swipeUp() }
        sleep(1)
        let rows = (1...24).map { app.staticTexts["Chapter \($0)"].firstMatch }
        guard let row = rows.first(where: { $0.exists && $0.isHittable }) else { return XCTFail("no chapter on the screen") }
        let place = row.frame.minY
        snap("return-scrolled-before")
        away()
        snap("return-scrolled-after")
        XCTAssertTrue(row.exists)
        XCTAssertEqual(row.frame.minY, place, accuracy: 2, "the list stands where it was left")
    }

    func testUprightStands() { layouts(.portrait, sidebar: false) }
    func testUprightWithASidebarOnItsSideStands() throws { try XCTSkipUnless(pad); layouts(.portrait, sidebar: true) }
    func testOnItsSideStands() throws { try XCTSkipUnless(pad); layouts(.landscapeLeft, sidebar: false) }
    func testOnItsSideWithASidebarStands() throws { try XCTSkipUnless(pad); layouts(.landscapeLeft, sidebar: true) }
}
