import XCTest

/// iPad: everything that opens over a page, opened and closed in each of the ways there are, upright
/// and on its side. Drag down (from its title, and from what it shows, where that is at its top), a tap
/// beside it, its button. One that stays open fails.
final class SheetTours: ScreenshotTests {
    /// `title`: its bar's. `done`: its button; nil for a popover, which has none.
    private struct Thing {
        var title: String
        var marker: String
        var done: String?
        /// Wide, for lists and text, or the small form.
        var wide = true
        /// It opens at the top of what it shows, so a drag there closes it too.
        var top = true
        /// As large as the window lets it be, for a picture that wants the room.
        var full = false
        let open: () -> Void
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func needsPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPhone's sheets have their own tours")
        executionTimeAllowance = 420
    }

    private func turn(_ side: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = side
        sleep(2)
    }

    private func called(_ side: UIDeviceOrientation) -> String { side == .portrait ? "upright" : "on its side" }

    private func drag(from: CGPoint, to: CGPoint) {
        let screen = app.coordinate(withNormalizedOffset: .zero)
        screen.withOffset(CGVector(dx: from.x, dy: from.y))
            .press(forDuration: 0.05, thenDragTo: screen.withOffset(CGVector(dx: to.x, dy: to.y)), withVelocity: XCUIGestureVelocity(rawValue: 900), thenHoldForDuration: 0)
    }

    private func check(_ thing: Thing, _ side: UIDeviceOrientation) {
        let name = "\(thing.title), \(called(side))"
        let bar = app.navigationBars[thing.title]
        func open() -> Bool {
            thing.open()
            guard element(thing.marker).waitForExistence(timeout: 25) else { XCTFail("\(name) didn't open"); return false }
            sleep(1)
            return true
        }
        func closed(_ how: String) {
            XCTAssertTrue(element(thing.marker).waitForNonExistence(timeout: 5), "\(name): \(how) left it open")
            sleep(1)
        }

        guard open() else { return }
        snap("sheet-\(side == .portrait ? "p" : "l")-\(thing.title.filter(\.isLetter))")
        let popover = app.popovers.firstMatch.exists
        XCTAssertEqual(popover, thing.done == nil, "\(name): a popover only for what hangs from a spot")
        if !popover {
            let width = bar.frame.width
            if thing.wide { XCTAssertGreaterThan(width, 700, "\(name) is wide enough to read, at \(width)") }
            if thing.full {
                XCTAssertGreaterThan(width, app.frame.width * 0.8, "\(name) uses the window, at \(width)")
                XCTAssertLessThan(width, app.frame.width - 40, "\(name) leaves some of the page to tap, at \(width)")
            } else {
                XCTAssertLessThan(width, 800, "\(name) leaves the page beside it, at \(width)")
            }
            XCTAssertEqual(bar.frame.midX, app.frame.midX, accuracy: 4, "\(name) is in the middle")
        }

        let area = popover ? app.popovers.firstMatch.frame : bar.frame
        drag(from: CGPoint(x: area.minX + area.width * 0.3, y: popover ? area.minY + 30 : area.midY),
             to: CGPoint(x: area.minX + area.width * 0.3, y: app.frame.height * 0.95))
        closed("a drag from its top")

        // On its side an 11-inch iPad shows a talk from its end, not its top: a drag there scrolls it.
        if thing.top, thing.title != "Ask" || side == .portrait, open() {
            let from = popover ? app.popovers.firstMatch.frame.midY : bar.frame.maxY + 130
            drag(from: CGPoint(x: area.midX + 30, y: from), to: CGPoint(x: area.midX + 30, y: app.frame.height * 0.97))
            closed("a drag on what it shows")
        }
        if open() {
            if popover { dismissPopover() } else { tapAt(thing.full ? 0.012 : 0.04, 0.45) }
            closed("a tap beside it")
        }
        if let done = thing.done, open() {
            let button = element(done).exists ? element(done) : bar.buttons[done]
            button.tap()
            closed("its button")
        }
        XCTAssertTrue(app.state == .runningForeground)
    }

    private func checkAll(_ things: [Thing], sides: [UIDeviceOrientation] = [.portrait, .landscapeLeft]) {
        for side in sides {
            turn(side)
            for thing in things { check(thing, side) }
        }
        turn(.portrait)
    }

    // MARK: Getting there

    private func openBookPage(_ id: String = "b-1") {
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.\(id)").tap()
        wait("bookdetail.title")
        sleep(1)
    }

    private func openReader() {
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        sleep(1)
    }

    private func showBookControls() {
        if !element("book.close").exists { tapAt(0.5, 0.3) }
        wait("book.close")
    }

    private func pick(_ id: String, _ title: String) {
        showBookControls()
        // On iPad they have a button of their own.
        if id == "book.who", element("book.people").exists { element("book.people").tap(); return }
        wait("book.more").tap()
        let entry = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", id, title)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 6), "the menu has \(title)")
        entry.tap()
    }

    // MARK: Tours

    func testBookReaderPanelsUpright() throws { try bookReaderPanels(first, .portrait) }
    func testBookReaderPanelsOnItsSide() throws { try bookReaderPanels(first, .landscapeLeft) }
    func testBookReaderToolsUpright() throws { try bookReaderPanels(second, .portrait) }
    func testBookReaderToolsOnItsSide() throws { try bookReaderPanels(second, .landscapeLeft) }

    private func bookReaderPanels(_ things: [Thing], _ side: UIDeviceOrientation) throws {
        try needsPad()
        launch()
        openBookPage()
        openReader()
        checkAll(things, sides: [side])
    }

    private var first: [Thing] {
        [
            Thing(title: "Contents", marker: "contents.nav-0", done: "contents.done") { self.showBookControls(); self.wait("book.contents").tap() },
            Thing(title: "Reading", marker: "settings.mode", done: nil) { self.showBookControls(); self.wait("book.settings").tap() },
            Thing(title: "Catch Up", marker: "catchup.list", done: "catchup.done") { self.showBookControls(); self.wait("book.catchup").tap() },
            Thing(title: "People", marker: "who.list", done: "who.done") { self.pick("book.who", "People") },
            // A drag on the map moves the map (PeopleTours).
            Thing(title: "Cast Map", marker: "castmap.everyone", done: "castmap.done", top: false, full: true) { self.pick("book.castMap", "Cast Map") },
        ]
    }

    private var second: [Thing] {
        [
            Thing(title: "Ask", marker: "ask.field", done: "ask.done") { self.pick("book.ask", "Ask") },
            Thing(title: "My Theories", marker: "theories.field", done: "theories.done") { self.pick("book.theories", "My Theories") },
            // It opens where the reader is, which may be further down.
            Thing(title: "Timeline", marker: "timeline.list", done: "timeline.done", top: false) { self.pick("book.timeline", "Timeline") },
            Thing(title: "Find in Book", marker: "find.field", done: nil) { self.pick("book.find", "Find in Book") },
        ]
    }

    /// The map over People closes to People, in every way there is.
    func testCastMapOverPeople() throws {
        try needsPad()
        launch(["-cast", "25"])
        openBookPage()
        openReader()
        for side in [UIDeviceOrientation.portrait, .landscapeLeft] {
            turn(side)
            pick("book.who", "People")
            check(Thing(title: "Cast Map", marker: "castmap.everyone", done: "castmap.done", top: false, full: true) { self.wait("people.map", 12).tap() }, side)
            XCTAssertTrue(element("who.list").exists, "the list is still there, \(called(side))")
            element("who.done").tap()
            XCTAssertTrue(element("who.list").waitForNonExistence(timeout: 5))
        }
        turn(.portrait)
    }

    /// Dragged shut with something typed, it is there again.
    func testTypedWordsStay() throws {
        try needsPad()
        launch()
        openBookPage()
        openReader()
        for (id, title, field) in [("book.ask", "Ask", "ask.field"), ("book.theories", "My Theories", "theories.field")] {
            pick(id, title)
            wait(field, 10).tap()
            element(field).typeText("The lamp is a signal")
            let bar = app.navigationBars[title].frame
            drag(from: CGPoint(x: bar.minX + bar.width * 0.3, y: bar.midY), to: CGPoint(x: bar.minX + bar.width * 0.3, y: app.frame.height * 0.95))
            XCTAssertTrue(element(field).waitForNonExistence(timeout: 5), "\(title) closes with words in it")
            pick(id, title)
            XCTAssertTrue(((wait(field, 10).value as? String) ?? "").contains("The lamp is a signal"), "\(title) kept them")
            app.navigationBars[title].buttons["Done"].tap()
            sleep(1)
        }
    }

    /// Down a long list a drag scrolls; at its top it closes.
    func testALongListScrollsFirst() throws {
        try needsPad()
        launch(["-cast", "80"])
        openBookPage()
        openReader()
        pick("book.who", "People")
        let list = wait("who.list", 15)
        sleep(1)
        list.swipeUp()
        list.swipeUp()
        sleep(1)
        let frame = list.frame
        drag(from: CGPoint(x: frame.midX, y: frame.midY - 100), to: CGPoint(x: frame.midX, y: frame.midY + 100))
        sleep(1)
        XCTAssertTrue(list.exists, "further down, a drag scrolls")
        // Back up to where the first card is clear of the bar: a little further down it lies under the bar,
        // and a drag still scrolls.
        let first = element("people.map"), bar = app.navigationBars["People"].frame
        for _ in 0..<12 where list.exists && !(first.exists && first.frame.minY >= bar.maxY) { list.swipeDown(); sleep(1) }
        XCTAssertTrue(list.exists, "scrolling back up doesn't close it")
        XCTAssertTrue(first.exists && first.frame.minY >= bar.maxY, "back at its top")
        drag(from: CGPoint(x: bar.midX + 30, y: bar.maxY + 130), to: CGPoint(x: bar.midX + 30, y: app.frame.height * 0.97))
        XCTAssertTrue(list.waitForNonExistence(timeout: 5), "and at the top it closes")
    }

    /// What hangs from a word on the page.
    func testPersonCard() throws {
        try needsPad()
        for side in [UIDeviceOrientation.portrait, .landscapeLeft] {
            for way in ["drag", "beside"] {
                launch(["-castDemo", "-whoDemo", "Wren"])
                turn(side)
                openBookPage()
                wait("bookdetail.read").tap()
                wait("person.card", 60)
                sleep(2)
                let card = app.popovers.firstMatch
                XCTAssertTrue(card.exists, "beside the word")
                if way == "drag" {
                    drag(from: CGPoint(x: card.frame.midX, y: card.frame.minY + 40), to: CGPoint(x: card.frame.midX, y: card.frame.minY + 400))
                } else { dismissPopover() }
                XCTAssertTrue(element("person.card").waitForNonExistence(timeout: 5), "the person's card, \(called(side)): \(way) left it open | app: \(perf)")
                app.terminate()
            }
        }
        turn(.portrait)
    }

    func testExplain() throws {
        try needsPad()
        for side in [UIDeviceOrientation.portrait, .landscapeLeft] {
            for way in ["drag", "beside", "button"] {
                launch(["-explainDemo"])
                turn(side)
                openBookPage()
                wait("bookdetail.read").tap()
                wait("explain.done", 60)
                sleep(2)
                let bar = app.navigationBars["Explain"].frame
                switch way {
                case "drag": drag(from: CGPoint(x: bar.minX + 120, y: bar.midY), to: CGPoint(x: bar.minX + 120, y: app.frame.height * 0.95))
                case "beside": tapAt(0.04, 0.45)
                default: element("explain.done").tap()
                }
                XCTAssertTrue(element("explain.done").waitForNonExistence(timeout: 5), "Explain, \(called(side)): \(way) left it open")
                app.terminate()
            }
        }
        turn(.portrait)
    }

    func testMarginNote() throws {
        try needsPad()
        launch(["-castDemo", "-marginNotes"])
        openBookPage()
        openReader()
        for side in [UIDeviceOrientation.portrait, .landscapeLeft] {
            turn(side)
            waitForBookPage()
            if element("book.close").exists { tapAt(0.5, 0.3); sleep(1) }
            for way in ["drag", "beside"] {
                let marks = app.webViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Note on '"))
                var mark: XCUIElement?
                let deadline = Date().addingTimeInterval(20)
                while mark == nil, Date() < deadline {
                    mark = (0..<marks.count).map { marks.element(boundBy: $0) }.first { $0.exists && app.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
                    usleep(400_000)
                }
                guard let mark else { XCTFail("no mark on the page, \(called(side))"); continue }
                mark.tap()
                wait("note.card", 6)
                sleep(1)
                let card = app.popovers.firstMatch.frame
                if way == "drag" { drag(from: CGPoint(x: card.midX, y: card.minY + 30), to: CGPoint(x: card.midX, y: card.minY + 380)) } else { dismissPopover() }
                XCTAssertTrue(element("note.card").waitForNonExistence(timeout: 5), "the note, \(called(side)): \(way) left it open | app: \(perf)")
                sleep(1)
            }
        }
        turn(.portrait)
    }

    func testBookPagePanelsUpright() throws { try bookPagePanels(.portrait) }
    func testBookPagePanelsOnItsSide() throws { try bookPagePanels(.landscapeLeft) }

    func testBookPageToolsUpright() throws { try bookPageTools(.portrait) }
    func testBookPageToolsOnItsSide() throws { try bookPageTools(.landscapeLeft) }

    private func more(_ id: String, _ title: String) {
        wait("bookdetail.more").tap()
        // A menu's entries come without their identifiers; the page's own tools, under the menu, have
        // the same names and theirs.
        let entry = app.buttons.matching(NSPredicate(format: "identifier == %@ OR (label == %@ AND identifier == '')", id, title)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 6), "the page's menu has \(title)")
        entry.tap()
    }

    private func bookPagePanels(_ side: UIDeviceOrientation) throws {
        try needsPad()
        launch()
        openBookPage()
        checkAll([
            Thing(title: "Contents", marker: "contents.nav-0", done: "contents.done") { self.wait("bookdetail.goto").tap() },
            Thing(title: "Catch Up", marker: "catchup.list", done: "catchup.done") { self.more("book.catchUp", "Catch Up") },
            Thing(title: "People", marker: "who.list", done: "who.done") { self.more("book.who", "People") },
            Thing(title: "Cast Map", marker: "castmap.everyone", done: "castmap.done", top: false, full: true) { self.more("book.castMap", "Cast Map") },
        ], sides: [side])
    }

    private func bookPageTools(_ side: UIDeviceOrientation) throws {
        try needsPad()
        launch()
        openBookPage()
        checkAll([
            Thing(title: "Ask", marker: "ask.field", done: "ask.done") { self.more("book.ask", "Ask") },
            Thing(title: "My Theories", marker: "theories.field", done: "theories.done") { self.more("book.theories", "My Theories") },
            Thing(title: "Find in Book", marker: "find.done", done: "find.done") { self.more("book.find", "Find in Book") },
        ], sides: [side])
        app.terminate()
        launch()
        openBookPage("b-2")
        checkAll([
            Thing(title: "After the Last Page", marker: "ending.list", done: "brief.done") { self.scrollTo("bookdetail.afterword").tap() },
        ], sides: [side])
    }

    func testChapterReaderPanels() throws {
        try needsPad()
        launch()
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state")
        sleep(1)
        checkAll([
            // It opens at the chapter being read.
            Thing(title: "Chapters", marker: "chapters.done", done: "chapters.done", top: false) { self.showControls(); self.wait("reader.chapters").tap() },
            Thing(title: "Reading", marker: "settings.mode", done: nil) { self.showControls(); self.wait("reader.settings").tap() },
            // Beside the word.
            Thing(title: "Definition", marker: "lookup.save", done: nil) {
                if self.element("reader.close").exists { self.tapAt(0.5, 0.3); sleep(1) }
                for y: CGFloat in [0.42, 0.44, 0.46, 0.5] where !self.element("lookup.save").exists {
                    self.app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: y)).press(forDuration: 1)
                    _ = self.element("lookup.save").waitForExistence(timeout: 4)
                }
            },
        ])
    }

    func testNovelShelfPanels() throws {
        try needsPad()
        launch()
        wait("library.shelf", 10)
        checkAll([
            Thing(title: "Categories", marker: "categories.save", done: "Cancel", wide: false) {
                if !self.element("library.novel.n-tide").exists { self.app.segmentedControls.buttons["Novels"].tap() }
                self.wait("library.novel.n-tide").press(forDuration: 1)
                self.app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Categories'")).firstMatch.tap()
            },
            Thing(title: "Migrate Source", marker: "migrate.n-ember-qp", done: "Cancel") {
                self.wait("library.novel.n-ember").press(forDuration: 1)
                self.app.buttons["Migrate Source"].tap()
            },
        ])
    }

    func testBookShelfPanelsUpright() throws { try bookShelfPanels(.portrait) }
    func testBookShelfPanelsOnItsSide() throws { try bookShelfPanels(.landscapeLeft) }

    private func bookShelfPanels(_ side: UIDeviceOrientation) throws {
        try needsPad()
        launch(["-aiBooks"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        wait("shelf.tools", 15)
        checkAll([
            Thing(title: "What to Read Next", marker: "next.done", done: "next.done") { self.scrollTo("shelf.tools.next", up: true).tap() },
            Thing(title: "Search Inside Books", marker: "find.done", done: "find.done") { self.scrollTo("shelf.tools.search", up: true).tap() },
            Thing(title: "Year in Books", marker: "year.done", done: "year.done") { self.scrollTo("shelf.tools.year", up: true).tap() },
            Thing(title: "The Glass Lantern", marker: "getsheet.done", done: "getsheet.done") { self.scrollTo("shelf.discover.101").tap() },
        ], sides: [side])
    }

    func testPractice() throws {
        try needsPad()
        launch()
        tab("Settings").tap()
        scrollTo("settings.wordbank").tap()
        wait("wordbank.practice", 10)
        checkAll([Thing(title: "3 to Go", marker: "practice.word", done: "practice.done", wide: false) { self.wait("wordbank.practice").tap() }])
    }

    /// The cover on its own: out of the page's cover, and back into it.
    func testCover() throws {
        try needsPad()
        launch()
        openFirstNovel()
        for side in [UIDeviceOrientation.portrait, .landscapeLeft] {
            turn(side)
            for drags in [true, false] {
                wait("novel.cover").tap()
                wait("cover.image")
                sleep(1)
                if drags { drag(from: CGPoint(x: app.frame.midX, y: app.frame.height * 0.4), to: CGPoint(x: app.frame.midX, y: app.frame.height * 0.9)) } else { wait("cover.close").tap() }
                XCTAssertTrue(element("cover.image").waitForNonExistence(timeout: 5), "the cover, \(called(side)), \(drags ? "dragged" : "by its button")")
                XCTAssertTrue(waitHittable(wait("novel.cover")))
            }
        }
    }
}
