import XCTest

/// iPad: every main screen upright and on its side, photographed, and measured: nothing in a phone's
/// column with the rest of the screen empty, and siblings that start at the same edge.
final class PadLayoutTours: ScreenshotTests {
    private let sides: [UIDeviceOrientation] = [.portrait, .landscapeLeft]
    /// The Library's margin, which every page keeps.
    private let margin: CGFloat = 20

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func needsPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPad's layout")
        executionTimeAllowance = 600
    }

    private var width: CGFloat { app.frame.width }

    /// Shows the screen on both sides; `look` measures it.
    private func bothSides(_ name: String, _ look: (_ onItsSide: Bool, _ named: String) -> Void) {
        for side in sides {
            XCUIDevice.shared.orientation = side
            sleep(2)
            let flat = side == .landscapeLeft
            let before = Date()
            snap("pad-\(name)-\(flat ? "l" : "p")")
            // The test tool waits a minute for an animation that says nothing of its end: which one is it?
            if Date().timeIntervalSince(before) > 20 { print("never still, \(name) \(flat ? "on its side" : "upright"): \(animationsSaid)") }
            look(flat, "\(name), \(flat ? "on its side" : "upright")")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
    }

    /// Covers in columns: from the margin on, as many as fill the width, none smaller than a phone's.
    private func assertGrid(_ prefix: String, gap: CGFloat, _ named: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(self.first(prefix).waitForExistence(timeout: 5), named, file: file, line: line)
        let covers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
            .map(\.frame).filter { $0.width > 40 && $0.minY > 0 && $0.minY < app.frame.height }
        let xs = Set(covers.map { ($0.minX * 2).rounded() / 2 }).sorted()
        guard xs.count > 1, let first = xs.first, let cover = covers.first else { return XCTFail("\(named): no grid of \(prefix)", file: file, line: line) }
        XCTAssertEqual(first, margin, accuracy: 3, "\(named): the covers start at the Library's edge", file: file, line: line)
        XCTAssertGreaterThan(cover.width, 125, "\(named): covers large enough for an iPad", file: file, line: line)
        XCTAssertLessThan(cover.width, 260, "\(named): and not blown up", file: file, line: line)
        let columns = (width - margin * 2 + gap) / (xs[1] - first)
        XCTAssertEqual(columns, columns.rounded(), accuracy: 0.08, "\(named): the columns fill the width", file: file, line: line)
    }

    /// The top of a book's or a novel's page.
    private func assertPage(cover: String, title: String, read: String, text: String, _ flat: Bool, _ named: String, width: CGFloat? = nil,
                            file: StaticString = #filePath, line: UInt = #line) {
        let width = width ?? self.width
        let art = wait(cover).frame, name = wait(title).frame, button = wait(read).frame, words = wait(text).frame
        XCTAssertEqual(art.minX, margin, accuracy: 3, "\(named): the cover starts at the Library's edge", file: file, line: line)
        XCTAssertGreaterThan(art.width, 200, "\(named): a cover for an iPad", file: file, line: line)
        XCTAssertGreaterThan(name.minX, art.maxX, "\(named): the title is beside it", file: file, line: line)
        XCTAssertGreaterThan(button.minX, art.maxX - 4, "\(named): so is the button", file: file, line: line)
        XCTAssertLessThan(button.maxY, art.maxY + 4, "\(named): not under it", file: file, line: line)
        if flat {
            XCTAssertGreaterThan(words.minX, width / 2, "\(named): the description has the other half", file: file, line: line)
            XCTAssertLessThan(words.minY, art.midY, "\(named): from the top", file: file, line: line)
        } else {
            XCTAssertEqual(words.minX, margin, accuracy: 3, "\(named): the description starts at the page's edge", file: file, line: line)
            XCTAssertGreaterThan(words.minY, art.maxY, "\(named): under the cover", file: file, line: line)
            // Lines end at a word, not at the edge itself. What kind of read it is may stand beside it.
            let beside = element("before.kind"), end = beside.exists && beside.frame.minX > words.minX + 50 ? beside.frame.maxX : words.maxX
            XCTAssertGreaterThan(end, width - margin - 120, "\(named): and it goes to the page's edge: no empty band", file: file, line: line)
        }
    }

    func testShelves() throws {
        try needsPad()
        launch(["-aiBooks"])
        wait("library.novel.n-ember", 15)
        var tops: [Bool: CGFloat] = [:]
        bothSides("library-novels") { flat, named in
            assertGrid("library.novel.", gap: 12, named)
            tops[flat] = element("library.shelf").frame.minY
        }
        app.segmentedControls.buttons["Books"].tap()
        wait("shelf.continue", 15)
        bothSides("library-books") { flat, named in
            XCTAssertEqual(element("library.shelf").frame.minY, tops[flat] ?? 0, accuracy: 3, "\(named): starts where the novels do | \(element("library.metrics").label)")
            let cover = first("shelf.continue.").frame
            XCTAssertEqual(cover.minX, margin, accuracy: 3, named)
            XCTAssertGreaterThan(cover.width, 150, "\(named): the shelf's covers are as large as the grid's")
        }
        wait("shelf.discover.all", 10).tap()
        wait("discover.row.101", 10)
        bothSides("you-might-like") { _, named in
            let xs = Set(["101", "102", "103"].map { element("discover.row.\($0)") }.filter(\.exists).map { $0.frame.minX.rounded() })
            XCTAssertGreaterThan(xs.count, 1, "\(named): in columns, not one long list")
        }
    }

    func testBookPage() throws {
        try needsPad()
        launch(["-aiBooks", "-longText"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        for book in ["b-1", "b-2", "b-3"] {
            scrollTo("book.\(book)").tap()
            wait("bookdetail.title")
            sleep(2)
            bothSides("book-\(book)") { flat, named in
                if element("bookdetail.tags").exists {
                    XCTAssertLessThan(element("bookdetail.tags").frame.maxX, width - margin + 3, "\(named): the tags end at the edge")
                }
                if element("bookdetail.description").exists {
                    assertPage(cover: "bookdetail.cover", title: "bookdetail.title", read: "bookdetail.read", text: "bookdetail.description", flat, named)
                } else {
                    XCTAssertEqual(wait("bookdetail.cover").frame.minX, margin, accuracy: 3, named)
                    XCTAssertGreaterThan(wait("bookdetail.read").frame.minX, wait("bookdetail.cover").frame.maxX - 4, named)
                }
            }
            app.navigationBars.buttons.firstMatch.tap()
            wait("library.shelf", 5)
            sleep(1)
        }
    }

    /// Opened once and closed again at its cover: 0 % read, and still everything there is for a begun book, with
    /// what kind of read it is. Nothing scrolls that fits.
    func testABookOnlyOpened() throws {
        try needsPad()
        launch(["-aiBooks", "-longText", "-openedOnly"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-3").tap()
        wait("before.kind", 30)
        sleep(1)
        bothSides("book-only-opened") { flat, named in
            for tool in ["catchUp", "who", "ask"] { XCTAssertTrue(element("bookdetail.\(tool)").exists, "\(named): \(tool)") }
            assertPage(cover: "bookdetail.cover", title: "bookdetail.title", read: "bookdetail.read", text: "bookdetail.description", flat, named)
            let title = wait("bookdetail.title").frame.minY
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)), withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
            XCTAssertEqual(element("bookdetail.title").frame.minY, title, accuracy: 8, "\(named): it fits, and stays")
        }
        wait("bookdetail.more").tap()
        XCTAssertTrue(menuItem("book.ask", "Ask").waitForExistence(timeout: 5), "and in the menu")
        sleep(1)
        snap("pad-book-only-opened-menu")
    }

    func testNovelPage() throws {
        try needsPad()
        launch()
        openFirstNovel()
        sleep(2)
        bothSides("novel") { flat, named in
            assertPage(cover: "novel.cover", title: "novel.title", read: "novel.read", text: "novel.description", flat, named)
        }
        scrollTo("novel.related", up: true).tap()
        XCTAssertTrue(app.navigationBars["Related"].waitForExistence(timeout: 5))
        bothSides("related") { _, _ in }
    }

    /// Deep in a long list of chapters: turned, the same chapters are there, however much taller or lower
    /// the page's top has become.
    func testTurnedDeepInTheChapters() throws {
        try needsPad()
        launch()
        openFirstNovel()
        sleep(2)
        app.swipeUp()
        app.swipeUp()
        sleep(1)
        func shown() -> [String] {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'chapter.'")).allElementsBoundByIndex
                .filter { $0.frame.minY > 100 && $0.frame.maxY < app.frame.height - 60 }.map(\.identifier)
        }
        let before = shown()
        XCTAssertGreaterThan(before.count, 4)
        snap("pad-chapters-deep-p")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        snap("pad-chapters-deep-l")
        XCTAssertFalse(Set(before).isDisjoint(with: shown()), "on its side: \(before) and then \(shown())")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        snap("pad-chapters-deep-back")
        XCTAssertFalse(Set(before).isDisjoint(with: shown()), "upright again")
    }

    /// An unopened book: what there is to read about it is there at once, and nothing of it moves when the
    /// slower answers come.
    func testUnopenedBookDoesNotMove() throws {
        try needsPad()
        launch(["-aiBooks", "-longText", "-slowNetwork"])
        XCUIDevice.shared.orientation = .landscapeLeft
        wait("library.shelf", 20)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-3").tap()
        let words = wait("bookdetail.description", 10), title = wait("bookdetail.title")
        sleep(1)
        let before = (words.frame, title.frame, wait("bookdetail.cover").frame)
        snap("pad-unopened-early")
        XCTAssertGreaterThan(before.0.minX, width / 2, "the other half isn't empty")
        sleep(5)
        XCTAssertEqual(words.frame.minX, before.0.minX, accuracy: 1)
        XCTAssertEqual(words.frame.minY, before.0.minY, accuracy: 1)
        XCTAssertEqual(title.frame.minY, before.1.minY, accuracy: 1)
        XCTAssertEqual(wait("bookdetail.cover").frame, before.2)
        snap("pad-unopened-late")
    }

    /// Beside another app: as much as fits, and nothing past the window's edge.
    func testNarrowWindow() throws {
        try needsPad()
        for size: CGFloat in [678, 507] {
            launch(["-aiBooks", "-longText", "-cast", "25", "-windowWidth", "\(Int(size))"])
            wait("library.shelf", 10)
            app.segmentedControls.buttons["Books"].tap()
            wait("shelf.continue", 15)
            sleep(1)
            snap("pad-window-\(Int(size))-library")
            XCTAssertEqual(first("shelf.continue.").frame.width, size > 600 ? 160 : 96, accuracy: 4, "\(size): the shelf's covers")
            scrollTo("book.b-1").tap()
            wait("bookdetail.title")
            sleep(2)
            snap("pad-window-\(Int(size))-book")
            if size > 600 {
                assertPage(cover: "bookdetail.cover", title: "bookdetail.title", read: "bookdetail.read", text: "bookdetail.description", false, "\(size)", width: size)
            } else {
                XCTAssertLessThan(wait("bookdetail.cover").frame.width, 130, "\(size): the phone's cover")
                XCTAssertGreaterThan(wait("bookdetail.read").frame.minY, element("bookdetail.cover").frame.maxY - 4, "\(size): and the buttons under it")
            }
            XCTAssertLessThan(wait("bookdetail.goto").frame.maxX, size, "\(size): both buttons are in the window")
            wait("bookdetail.more").tap()
            let entry = menuItem("book.castMap", "Cast Map")
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            entry.tap()
            XCTAssertTrue(wait("castmap.everyone", 25).exists)
            sleep(2)
            snap("pad-window-\(Int(size))-map")
            XCTAssertLessThan(element("castmap.everyone").frame.maxX, size + 1, "\(size): the map is in the window")
            XCTAssertLessThan(wait("castmap.done").frame.maxX, size, "\(size): and its Done")
            app.terminate()
        }
    }

    /// With large text the description goes back under the buttons, and those keep their words.
    func testLargeText() throws {
        try needsPad()
        launch(["-aiBooks", "-longText", "-readerTheme", "sepia", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.title")
        sleep(2)
        bothSides("book-large-text") { _, named in
            let cover = wait("bookdetail.cover").frame, read = wait("bookdetail.read").frame, go = wait("bookdetail.goto").frame
            // Upright on an 11-inch one so large a text has a phone's page: a small cover, all else under it.
            if cover.width < 160 {
                XCTAssertGreaterThan(wait("bookdetail.title").frame.minX, cover.maxX, named)
                XCTAssertEqual(read.minX, margin, accuracy: 3, named)
                XCTAssertLessThan(go.maxX, width, "\(named): both buttons are on the screen")
                return
            }
            XCTAssertGreaterThan(read.minX, cover.maxX - 4, named)
            XCTAssertLessThan(go.maxX, width, "\(named): both buttons are on the screen")
            XCTAssertFalse(read.intersects(go.insetBy(dx: 1, dy: 1)), named)
            let words = wait("bookdetail.description").frame
            XCTAssertEqual(words.minX, margin, accuracy: 3, "\(named): under the cover, from the page's edge")
            XCTAssertGreaterThan(words.maxX, width - margin - 160, "\(named): no empty band")
        }
    }

    func testOtherTabs() throws {
        try needsPad()
        // The test tool may wait a minute a step for an animation's end.
        executionTimeAllowance = 900
        launch()
        tab("Updates").tap()
        wait("updates.n-ember", 10)
        bothSides("updates") { _, named in assertRow("updates.", named) }
        tab("History").tap()
        wait("history.resume.n-ember", 10)
        bothSides("history") { _, named in
            XCTAssertGreaterThan(wait("history.resume.n-ember").frame.maxX, width - 60, "\(named): its rows go to the edge, as in Updates")
        }
        tab("Browse").tap()
        wait("browse.source.lanternhall", 10)
        bothSides("browse") { _, named in assertRow("browse.source.", named) }
        wait("browse.segment").buttons["For You"].tap()
        wait("feed.n-quill", 10)
        bothSides("for-you") { _, named in assertGrid("feed.", gap: 14, named) }
        tab("Settings").tap()
        wait("settings.connection", 10)
        bothSides("settings") { _, named in
            assertListAndPage(named)
            XCTAssertTrue(element("settings.mode").exists, "\(named): a page is open beside the list from the start")
        }
        for (id, title) in [("display", "Display & Theme"), ("wordbank", "Highlights & Words"), ("storage", "Storage"), ("notifications", "Notifications")] {
            scrollTo("settings.\(id)").tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "\(title) opens")
            bothSides("settings-\(id)") { _, named in
                assertListAndPage(named)
                XCTAssertTrue(app.navigationBars[title].exists, "\(named): and stays")
                if id == "wordbank" { assertWordsLineUp(named) }
            }
        }
    }

    private let five = ["Library", "Updates", "History", "Browse", "Settings"]

    /// The bar at the top is always the same: these five, whatever was chosen in the sidebar, `lit` the chosen one.
    private func assertFive(lit: String, _ named: String, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.buttons.allElementsBoundByIndex.filter { $0.frame.midY < 80 && $0.frame.midY > 32 }
        let names = bar.map(\.label)
        // Upright on an 11-inch one the row is a little short: one end of it is behind an arrow.
        let missing = five.filter { !names.contains($0) }, arrow = names.contains("Previous Page") || names.contains("Next Page")
        XCTAssertLessThanOrEqual(missing.count, arrow ? 1 : 0, "\(named): \(missing) not in the bar, which has \(names)", file: file, line: line)
        for name in ["Books", "Downloads", "Highlights & Words"] {
            XCTAssertFalse(names.contains(name), "\(named): \(name) stayed in the bar", file: file, line: line)
        }
        XCTAssertTrue(bar.contains { $0.label == lit && $0.isSelected }, "\(named): \(lit) is lit", file: file, line: line)
    }

    /// Highlights & Words: its rows are as wide as the switch above them, whatever stands beside the page.
    private func assertWordsLineUp(_ named: String, file: StaticString = #filePath, line: UInt = #line) {
        let kinds = wait("wordbank.kind").frame
        let row = app.cells.containing(.any, identifier: "wordbank.practice").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(named): Practice", file: file, line: line)
        XCTAssertEqual(row.frame.minX, kinds.minX, accuracy: 3, "\(named): the rows start with the switch", file: file, line: line)
        XCTAssertEqual(row.frame.maxX, kinds.maxX, accuracy: 3, "\(named): and end with it", file: file, line: line)
    }

    private func hideSidebar() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'sidebar'")).firstMatch.tap()
        XCTAssertTrue(entry("Highlights & Words").waitForNonExistence(timeout: 5))
        sleep(1)
    }

    /// Settings: the list on the left, its page in all the rest, neither's title under the bar of tabs.
    private func assertListAndPage(_ named: String, file: StaticString = #filePath, line: UInt = #line) {
        let list = wait("settings.list").frame
        XCTAssertEqual(list.width, 340, accuracy: 60, "\(named): the list is a column", file: file, line: line)
        XCTAssertTrue(app.navigationBars["Settings"].exists, "\(named): with its title", file: file, line: line)
        // By its rows: the page itself goes on under the list, whose glass shows it.
        let rows = app.cells.allElementsBoundByIndex.map(\.frame).filter { $0.minX > list.maxX - 2 && $0.width > 100 }
        guard let row = rows.max(by: { $0.width < $1.width }) else { return XCTFail("\(named): no page beside the list", file: file, line: line) }
        XCTAssertLessThan(row.minX, list.maxX + 40, "\(named): the page starts at the list", file: file, line: line)
        XCTAssertGreaterThan(row.maxX, width - 40, "\(named): and goes to the edge", file: file, line: line)
        // In the tabs' row or, upright, right under it, where the system has it; not a bar lower. And it stays.
        let bars = app.navigationBars.allElementsBoundByIndex.map(\.frame)
        for title in bars {
            XCTAssertLessThan(title.minY, 100, "\(named): no empty band over the titles | \(animationsSaid)", file: file, line: line)
        }
        sleep(1)
        XCTAssertEqual(app.navigationBars.allElementsBoundByIndex.map(\.frame.minY), bars.map(\.minY), "\(named): nothing moves", file: file, line: line)
        assertTitlesClear(named, file: file, line: line)
    }

    /// No title and no search field of a page lies under the row of tabs.
    private func assertTitlesClear(_ named: String, file: StaticString = #filePath, line: UInt = #line) {
        let tabs = app.buttons.allElementsBoundByIndex.filter { (five + ["Previous Page", "Next Page"]).contains($0.label) && $0.frame.minY < 80 }.map(\.frame)
        for part in app.navigationBars.staticTexts.allElementsBoundByIndex + app.searchFields.allElementsBoundByIndex where part.frame.width > 0 {
            XCTAssertFalse(tabs.contains { $0.intersects(part.frame) },
                           "\(named): \(part.label) is under the tabs | \(animationsSaid)", file: file, line: line)
        }
    }

    // MARK: The sidebar

    /// A place in the sidebar, which is a list of cells or of buttons; not the Library's own switch.
    private func entry(_ name: String) -> XCUIElement {
        // Nor a row of Settings by the same name.
        let named = NSPredicate(format: "label == %@ AND NOT identifier BEGINSWITH 'settings.'", name)
        let cell = app.cells.matching(named).firstMatch
        if cell.exists { return cell }
        let part = app.segmentedControls.buttons[name], own = part.exists ? part.frame : .null
        let buttons = app.buttons.matching(named)
        return buttons.allElementsBoundByIndex.first { $0.frame != own } ?? buttons.element(boundBy: 99)
    }

    private func showSidebar(_ named: String, file: StaticString = #filePath, line: UInt = #line) {
        guard !entry("Highlights & Words").exists else { return }
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'sidebar'")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 4), "\(named): the sidebar has its button", file: file, line: line)
        button.tap()
        XCTAssertTrue(entry("Highlights & Words").waitForExistence(timeout: 4), "\(named): the sidebar shows every place", file: file, line: line)
        sleep(1)
    }

    private func shows(_ marker: String) -> Bool {
        let e = element(marker)
        return e.waitForExistence(timeout: 8) && waitHittable(e)
    }

    func testSidebar() throws {
        try needsPad()
        launch(["-aiBooks"])
        wait("library.novel.n-ember", 15)
        let places = [("Library", "library.novel.n-ember"), ("Books", "shelf.continue"), ("Updates", "updates.n-ember"), ("History", "history.resume.n-ember"),
                      ("Browse", "browse.source.lanternhall"), ("Downloads", "downloads.keepReading"), ("Highlights & Words", "wordbank.kind"), ("Settings", "settings.connection")]
        for side in sides {
            XCUIDevice.shared.orientation = side
            sleep(2)
            let flat = side == .landscapeLeft, how = flat ? "on its side" : "upright"
            var top: CGFloat = 0
            for (name, marker) in places {
                showSidebar(how)
                XCTAssertTrue(entry(name).exists, "\(how): \(name) is in the sidebar")
                entry(name).tap()
                XCTAssertTrue(element(marker).waitForExistence(timeout: 10), "\(how): \(name) opens")
                sleep(1)
                snap("pad-sidebar-\(name.lowercased().filter(\.isLetter))-\(flat ? "l" : "p")")
                if name == "Library" { top = element("library.shelf").frame.minY }
                if name == "Highlights & Words" { assertWordsLineUp("\(how), from the sidebar") }
                assertTitlesClear("\(how), \(name) from the sidebar")
                if name == "Books" { XCTAssertEqual(element("library.shelf").frame.minY, top, accuracy: 3, "\(how): the books start at their top, under the large title") }
                // Upright it went with the choice, and the bar is there.
                let tab = ["Books": "Library", "Downloads": "Settings", "Highlights & Words": "Settings"][name] ?? name
                if flat { XCTAssertTrue(entry(name).isSelected, "\(how): \(name) is lit in the sidebar") }
                else { assertFive(lit: tab, "\(how), \(name) chosen") }
            }
            for (name, tab) in [("Highlights & Words", "Settings"), ("Books", "Library")] {
                showSidebar(how)
                entry(name).tap()
                sleep(1)
                if flat { hideSidebar() }
                assertFive(lit: tab, "\(how), the sidebar put away on \(name)")
                snap("pad-bar-\(name.lowercased().filter(\.isLetter))-\(flat ? "l" : "p")")
                if name == "Highlights & Words" { assertWordsLineUp("\(how), the sidebar put away"); assertTitlesClear("\(how), the sidebar put away") }
            }
            XCTAssertTrue(shows("shelf.continue"), "\(how): the books are still there")
            showSidebar(how)
            XCTAssertTrue(entry("Books").isSelected, "\(how): Books is lit in the sidebar when it is back")
            let tops = places.map { entry($0.0).frame.minY }
            XCTAssertEqual(tops, tops.sorted(), "\(how): in their order, Settings last")
        }
        // The Library's own switch and the sidebar say the same.
        entry("Library").tap()
        XCTAssertTrue(shows("library.novel.n-ember"))
        app.segmentedControls.buttons["Books"].tap()
        XCTAssertTrue(shows("shelf.continue"))
        sleep(1)
        XCTAssertTrue(entry("Books").isSelected, "Books is the place now")
        snap("pad-sidebar-switched")
    }

    /// Turned, and started again: still where one was.
    func testPlaceIsKept() throws {
        try needsPad()
        let suite = "place-\(UUID().uuidString.prefix(8))"
        launch(["-aiBooks", "-storeSuite", suite])
        wait("library.novel.n-ember", 15)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        showSidebar("on its side")
        entry("Highlights & Words").tap()
        XCTAssertTrue(shows("wordbank.kind"))
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        snap("pad-place-turned-p")
        XCTAssertTrue(shows("wordbank.kind"), "turned upright")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertTrue(shows("wordbank.kind"), "and back")
        XCTAssertTrue(entry("Highlights & Words").exists, "with the sidebar out, as it was left")
        // The tabs come as it is turned upright: the titles make room for them every time, not only mostly.
        for turn in 1...3 {
            XCUIDevice.shared.orientation = .portrait
            sleep(3)
            let title = app.navigationBars.staticTexts["Settings"].firstMatch, tab = app.buttons.matching(NSPredicate(format: "label == 'Browse'")).firstMatch
            XCTAssertTrue(title.exists && tab.exists, "turn \(turn): the title and the tabs are there")
            if title.frame.midY <= tab.frame.maxY { snap("pad-place-under-\(turn)") }
            XCTAssertGreaterThan(title.frame.midY, tab.frame.maxY, "turn \(turn): the title is under the tabs")
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
        }
        app.terminate()
        launch(["-aiBooks", "-storeSuite", suite, "-keepShelf"])
        XCTAssertTrue(shows("wordbank.kind"), "and after a start")
        snap("pad-place-again-p")
        tab("Library").tap()
        wait("library.novel.n-ember", 15)
        app.segmentedControls.buttons["Books"].tap()
        XCTAssertTrue(shows("shelf.continue"))
        app.terminate()
        launch(["-aiBooks", "-storeSuite", suite, "-keepShelf"])
        XCTAssertTrue(shows("shelf.continue"), "a shelf is a place too")
    }

    /// A window as narrow as a phone: today's five tabs, and Settings a list that opens its pages.
    func testNarrowTabs() throws {
        try needsPad()
        launch(["-windowWidth", "380"])
        wait("library.novel.n-ember", 15)
        tab("Settings").tap()
        wait("settings.connection", 10)
        XCTAssertFalse(element("settings.list").exists && element("settings.mode").exists, "no page beside the list")
        snap("pad-narrow-settings")
        scrollTo("settings.wordbank").tap()
        wait("wordbank.kind", 8)
        snap("pad-narrow-words")
    }

    /// The map keeps room for itself, with the card beside it or, where there is too little, at its foot;
    /// what is in the bar starts and ends together.
    func testCastMap() throws {
        try needsPad()
        launch(["-cast", "25"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        if !element("book.close").exists { tapAt(0.5, 0.4) }
        wait("book.more").tap()
        let entry = menuItem("book.castMap", "Cast Map")
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        wait("castmap.everyone", 25)
        XCTAssertTrue(first("castmap.name.").waitForExistence(timeout: 15))
        sleep(2)
        let who = element("castmap.name.Wren Halloway").frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: who.midX, dy: who.minY + 12)).tap()
        wait("castmap.card", 5)
        func measure(_ named: String) {
            let sheet = app.navigationBars.element(boundBy: app.navigationBars.count - 1).frame, card = wait("castmap.card", 5).frame
            if card.minX > sheet.midX {
                XCTAssertGreaterThan(card.minX - sheet.minX, 510, "\(named): the map beside the card is no strip")
            } else {
                XCTAssertGreaterThan(card.minY, app.frame.midY, "\(named): the card is at the foot")
            }
        }
        bothSides("cast-map") { _, named in
            measure(named)
            assertWrensPeopleAreClear(named)
            let search = wait("castmap.search").frame, whole = wait("castmap.fit").frame, map = element("castmap.everyone").frame
            XCTAssertLessThan(search.minX - map.minX, 80, "\(named): the search starts where the kinds of tie do")
            XCTAssertLessThan(map.maxX - whole.maxX, 40, "\(named): and its row goes to the other edge")
        }
        wait("castmap.closeup").tap()
        wait("castmap.centre.Wren Halloway", 8)
        bothSides("cast-map-close-up") { _, named in measure(named) }
        wait("castmap.done").tap()
    }

    func testDownloadsAndWordbank() throws {
        try needsPad()
        launch()
        openFirstNovel()
        let chapter = scrollTo("chapter.n-ember-c18")
        chapter.swipeLeft()
        let download = app.buttons["Download"].firstMatch
        XCTAssertTrue(download.waitForExistence(timeout: 3))
        download.tap()
        app.navigationBars.buttons.firstMatch.tap()

        tab("Settings").tap()
        wait("settings.connection", 10)
        scrollTo("settings.downloads").tap()
        wait("downloads.novel.n-ember", 10)
        wait("downloads.keepReading", 5)
        bothSides("downloads") { _, named in
            assertRow("downloads.novel.", named)
            assertRow("downloads.keepReading", named)
        }

        scrollTo("settings.dictionaries").tap()
        wait("dictionaries.install.sample-en").tap()
        wait("dictionaries.installed.sample-en", 10)
        let field = wait("dictionaries.lookup")
        for term in ["burning", "warm ink"] {
            XCTAssertTrue(waitHittable(field))
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true {
                sleep(1)
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            }
            let existing = (field.value as? String) ?? ""
            if !existing.isEmpty, existing != "Look up a word" {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
            }
            field.typeText(term + "\n")
            if term == "burning" { wait("lookup.word") } else { wait("lookup.phrase") }
            wait("lookup.save").tap()
            wait("lookup.done").tap()
        }

        scrollTo("settings.wordbank").tap()
        wait("wordbank.entry.burning", 10)
        bothSides("wordbank-words") { _, named in assertRow("wordbank.entry.", named) }
        // A page opened from a page of Settings: the key goes back to that one.
        wait("wordbank.entry.burning").tap()
        wait("word.title", 5)
        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(element("word.title").waitForNonExistence(timeout: 5), "Command-[ goes back in Settings")
        XCTAssertTrue(wait("wordbank.entry.burning", 5).exists)
        wait("wordbank.kind").buttons["Highlights"].tap()
        wait("wordbank.entry.warm ink", 10)
        bothSides("wordbank-highlights") { _, named in assertRow("wordbank.entry.", named) }
    }

    private func assertRow(_ prefix: String, _ named: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = first(prefix).frame
        // In Settings a page is beside the list.
        let list = element("settings.list")
        XCTAssertLessThan(row.minX, (list.exists ? list.frame.maxX : 0) + 60, "\(named): its rows start at the left", file: file, line: line)
        XCTAssertGreaterThan(row.maxX, width - 140, "\(named): and go to the right", file: file, line: line)
    }

    /// The reader: a page upright, two on its side.
    func testReaders() throws {
        try needsPad()
        launch(["-aiBooks"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        bothSides("reader-book") { _, _ in }

        if !element("book.close").exists { tapAt(0.5, 0.4) }
        wait("book.close").tap()
        wait("bookdetail.title")
        app.navigationBars.buttons.firstMatch.tap()
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Novels"].tap()
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state", 10)
        bothSides("reader-novel") { flat, named in
            let pages = app.descendants(matching: .any).matching(identifier: "reader.pageText").allElementsBoundByIndex
                .map(\.frame).filter { $0.width > 100 && $0.height > 100 && $0.minX >= -2 && $0.maxX <= self.width + 2 }
            XCTAssertFalse(pages.isEmpty, "\(named): the page text renders")
            let left = pages.map(\.minX).min() ?? self.width, right = pages.map(\.maxX).max() ?? 0
            if flat {
                XCTAssertGreaterThan(pages.count, 1, "\(named): two pages side by side")
                XCTAssertLessThan(left, self.width * 0.25, "\(named): left page starts near the left")
                XCTAssertGreaterThan(right, self.width * 0.75, "\(named): right page reaches near the right")
            } else {
                XCTAssertGreaterThan(right - left, min(self.width - 120, 500), "\(named): uses the iPad's width")
            }
        }
        showControls()
        wait("reader.chapters").tap()
        XCTAssertTrue(app.navigationBars["Chapters"].waitForExistence(timeout: 5))
        wait("reader.chapter.n-ember-c5", 10)
        bothSides("reader-chapters") { _, named in
            let bar = app.navigationBars["Chapters"].frame
            let row = self.first("reader.chapter.").frame
            XCTAssertGreaterThan(bar.width, min(self.width - 80, 680), "\(named): the chapter sheet fills its iPad width")
            XCTAssertLessThan(row.minX - bar.minX, 60, "\(named): its rows start at the sheet's left")
            XCTAssertGreaterThan(row.maxX, bar.maxX - 80, "\(named): and go to the sheet's right")
        }
        wait("chapters.done").tap()
    }

    /// Upright one control sets how long a line is; with two pages on its side the margins do.
    func testLineLength() throws {
        try needsPad()
        launch()
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state", 10)
        func line() -> CGFloat {
            app.descendants(matching: .any).matching(identifier: "reader.pageText").allElementsBoundByIndex.map(\.frame.width).max() ?? 0
        }
        let before = line()
        showControls()
        wait("reader.settings").tap()
        // Its +: the row as a whole never counts as one that can be tapped.
        let longer = scrollTo("settings.lineLength-Increment")
        for _ in 0..<4 { longer.tap() }
        sleep(1)
        snap("pad-line-length-p")
        XCTAssertGreaterThan(line(), before + 100, "four steps make the lines on the page longer")
        dismissPopover()
        sleep(1)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        showControls()
        wait("reader.settings").tap()
        scrollTo("settings.turn")
        sleep(1)
        XCTAssertFalse(element("settings.lineLength").exists, "two pages: the margins set the lines")
        snap("pad-line-length-l")
        dismissPopover()
    }

    /// Find stands beside the text, and the pages found are gone through without it.
    func testFindBesideThePage() throws {
        try needsPad()
        launch()
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        for side in sides {
            XCUIDevice.shared.orientation = side
            sleep(2)
            let named = side == .landscapeLeft ? "on its side" : "upright"
            let field = element("find.field")
            pressFind { field.exists }
            XCTAssertTrue(field.waitForExistence(timeout: 6), "\(named): Command-F opens Find | \(perf)")
            if !element("find.result.0").exists {
                field.tap()
                field.typeText("warm map\n")
            }
            wait("find.result.0", 10)
            sleep(1)
            snap("pad-find-\(side == .landscapeLeft ? "l" : "p")")
            let card = app.popovers.firstMatch.frame
            XCTAssertLessThan(card.width, width * 0.6, "\(named): the page is seen beside it")
            XCTAssertGreaterThan(card.midX, width / 2, "\(named): at the side")
            element("find.result.0").tap()
            XCTAssertTrue(wait("find.at", 15).label.contains("1 of"), "\(named): it says which one this is")
            XCTAssertFalse(element("find.previous").isEnabled, "nothing before the first")
            snap("pad-find-step-\(side == .landscapeLeft ? "l" : "p")")
            wait("find.next").tap()
            sleep(2)
            XCTAssertTrue(wait("find.at").label.contains("2 of"), "\(named): the next one")
            // Pressed again if it came to nothing, as Command-F: the simulator loses a key now and then.
            for _ in 0..<2 where !element("find.at").label.contains("1 of") {
                app.typeKey("g", modifierFlags: [.command, .shift])
                sleep(2)
            }
            XCTAssertTrue(wait("find.at").label.contains("1 of"), "\(named): and back with the keyboard | \(perf)")
            wait("ask.back").tap()
            XCTAssertTrue(element("find.at").waitForNonExistence(timeout: 5), "\(named): the page being read has no steps")
            sleep(1)
        }
    }

    /// Held in two hands, everything but Close is where the thumbs are, in both readers.
    func testControlsAtTheThumb() throws {
        try needsPad()
        launch(["-aiBooks", "-castDemo"])
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.b-1").tap()
        wait("bookdetail.read").tap()
        waitForBookPage(timeout: 60)
        func check(_ reader: String, tools: [String], chapter: [String], show: () -> Void) {
            for side in sides {
                XCUIDevice.shared.orientation = side
                sleep(2)
                show()
                let named = "\(reader), \(side == .landscapeLeft ? "on its side" : "upright")"
                snap("pad-thumb-\(reader)-\(side == .landscapeLeft ? "l" : "p")")
                XCTAssertLessThan(wait("\(reader).close").frame.midY, 120, "\(named): Close stays at the top")
                var last: CGRect?
                for id in chapter + tools {
                    let button = wait(id)
                    let frame = button.frame
                    XCTAssertTrue(button.isHittable, "\(named): \(id)")
                    XCTAssertGreaterThan(frame.midY, app.frame.height - 90, "\(named): \(id) is at the foot")
                    XCTAssertLessThanOrEqual(frame.maxX, width, "\(named): \(id) is on the screen")
                    if let last { XCTAssertGreaterThanOrEqual(frame.minX, last.maxX - 1, "\(named): \(id) stands clear of the one before") }
                    last = frame
                }
                XCTAssertGreaterThan(wait(tools[0]).frame.minX, width / 2, "\(named): the tools are at the right")
                let button = wait("\(reader).settings").frame
                wait("\(reader).settings").tap()
                XCTAssertTrue(wait("settings.mode", 6).isHittable)
                // It grows out of its button, over it, as the system's do now.
                let card = app.popovers.firstMatch.frame
                XCTAssertTrue(app.frame.contains(card), "\(named): the settings are on the screen whole, at \(card)")
                XCTAssertTrue(card.insetBy(dx: -40, dy: -40).contains(CGPoint(x: button.midX, y: button.midY)), "\(named): at their button, \(button)")
                XCTAssertGreaterThanOrEqual(card.minX, width * 0.5, "\(named): and the page is seen beside them")
                dismissPopover()
                XCTAssertTrue(element("settings.mode").waitForNonExistence(timeout: 5))
            }
        }
        check("book", tools: ["book.contents", "book.settings", "book.people", "book.more"], chapter: ["book.prev", "book.progress", "book.next"]) {
            if !element("book.close").exists { tapAt(0.5, 0.4) }
        }
        if !element("book.close").exists { tapAt(0.5, 0.4) }
        wait("book.people").tap()
        XCTAssertTrue(wait("who.list", 15).exists, "People is one tap away")
        element("who.done").tap()
        XCTAssertTrue(element("who.list").waitForNonExistence(timeout: 5))
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        if !element("book.close").exists { tapAt(0.5, 0.4) }
        wait("book.close").tap()
        wait("bookdetail.title")
        app.navigationBars.buttons.firstMatch.tap()
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Novels"].tap()
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state", 10)
        check("reader", tools: ["reader.chapters", "reader.settings", "reader.more"], chapter: ["reader.prev", "reader.progress", "reader.next"]) { showControls() }
    }
}
