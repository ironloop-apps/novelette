import XCTest

/// How This World Works, Still Open in Catch Up, and the good places to stop, on iPhone and on iPad
/// upright and on its side.
final class NotebookTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func openBookPage(_ id: String = "b-1") {
        wait("library.shelf", 15)
        app.segmentedControls.buttons["Books"].tap()
        scrollTo("book.\(id)").tap()
        wait("bookdetail.title")
        sleep(1)
    }

    private func openReader() {
        wait("bookdetail.read").tap()
        waitForBookPage("Part 2")
    }

    private func showBookControls() {
        if !element("book.close").exists { tapAt(0.5, 0.3) }
        wait("book.close")
    }

    private func hideBookControls() {
        if element("book.close").exists { tapAt(0.5, 0.3) }
        XCTAssertTrue(element("book.close").waitForNonExistence(timeout: 6))
    }

    private func openWorld() {
        showBookControls()
        // The server's answer comes after the page.
        sleep(2)
        wait("book.more").tap()
        let item = menuItem("book.world", "How This World Works")
        XCTAssertTrue(item.waitForExistence(timeout: 8), "the menu has it beside the Timeline")
        item.tap()
        wait("world.list", 8)
        sleep(1)
    }

    /// As it stands, and on iPad on its side too.
    private func everySide(_ name: String, _ look: (_ named: String) -> Void = { _ in }) {
        for side in pad ? [UIDeviceOrientation.portrait, .landscapeLeft] : [.portrait] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            let named = name + (side == .portrait ? "" : "-l")
            snap(named)
            look(named)
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
    }

    // MARK: How this world works

    func testHowThisWorldWorks() {
        launch(["-notebook", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        let page = element("book.page").label
        openWorld()
        everySide("world-01-list") { named in
            let first = wait("world.entry.w1").frame, second = wait("world.entry.w2").frame, list = element("world.list").frame
            if pad {
                XCTAssertEqual(first.minY, second.minY, accuracy: 3, "\(named): two beside each other")
                // An entry's own frame is that of what is in it, and text that can be selected counts 16
                // points more on either side. The columns show in what stands at their left edge.
                let left = element("world.w1.told").frame, right = wait("world.w2.told").frame
                XCTAssertGreaterThan(right.minX, first.maxX, "\(named): neither runs into the other")
                XCTAssertEqual(right.minX - list.midX, 14, accuracy: 3, "\(named): each as wide, 28 apart")
                XCTAssertEqual(left.minX - list.minX, list.maxX - (2 * right.minX - 28 - left.minX), accuracy: 6, "\(named): in the middle of the sheet")
            } else {
                XCTAssertLessThan(app.navigationBars["How This World Works"].frame.minY, app.frame.height * 0.2, "\(named): open at its full height")
                XCTAssertGreaterThan(second.minY, first.maxY - 1, "\(named): one under the other")
            }
        }
        if let bar = Optional(app.navigationBars["How This World Works"]), bar.exists { assertSepia(under: bar, "How This World Works") }

        // What stood there before is folded away.
        XCTAssertFalse(element("world.w1.earlier.0").exists)
        scrollTo("world.w1.earlier").tap()
        XCTAssertTrue(wait("world.w1.earlier.0").exists)
        XCTAssertTrue(element("world.w1.earlier.1").exists, "all of it, the newest first")
        everySide("world-02-earlier")

        // One topic, then a search through all of them.
        wait("world.filter.place").tap()
        sleep(1)
        XCTAssertFalse(element("world.entry.w1").exists)
        XCTAssertTrue(element("world.entry.w4").exists)
        snap("world-03-places")
        openSearch("Search This World").tap()
        app.typeText("bells")
        sleep(1)
        XCTAssertTrue(element("world.entry.w6").exists)
        XCTAssertTrue(element("world.entry.w7").exists, "from another topic than the one picked")
        XCTAssertFalse(element("world.entry.w4").exists)
        snap("world-04-search")

        // The passage, with the way back to the page left.
        element("world.w6.told").tap()
        XCTAssertTrue(element("world.list").waitForNonExistence(timeout: 6))
        XCTAssertTrue(wait("ask.back", 25).exists, "a look, with the way back")
        waitForBookPage("Part 1")
        sleep(1)
        snap("world-05-passage")
        wait("ask.back").tap()
        waitForBookPage("Part 2")
        XCTAssertEqual(element("book.page").label, page, "back where reading was")
    }

    /// From the book's page, in the dark and with the largest text; dragged down it closes.
    func testTheWorldFromTheBooksPage() {
        launch(["-notebook", "-readerTheme", "dark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        openBookPage()
        sleep(2)
        wait("bookdetail.more").tap()
        let item = menuItem("book.world", "How This World Works")
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        item.tap()
        wait("world.list", 8)
        everySide("world-06-large-text") { named in
            let entry = wait("world.entry.w1").frame
            XCTAssertGreaterThan(entry.width, element("world.list").frame.width * 0.7, "\(named): one column, as wide as the sheet")
            XCTAssertLessThanOrEqual(entry.maxX, app.frame.maxX, named)
        }
        let bar = app.navigationBars["How This World Works"]
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.98)))
        XCTAssertTrue(element("world.list").waitForNonExistence(timeout: 5), "a drag down closes it")
    }

    /// Being written it says so quietly; of a book that explains nothing, or from an older server, not a word.
    func testTheWorldBeingWrittenAndNone() {
        launch(["-notebook", "-worldState", "writing"])
        openBookPage()
        openReader()
        openWorld()
        XCTAssertTrue(wait("world.writing").exists)
        everySide("world-07-writing")
        wait("world.done").tap()
        app.terminate()

        for arguments in [["-notebook", "-worldState", "none"], []] {
            launch(arguments)
            openBookPage()
            openReader()
            showBookControls()
            sleep(2)
            wait("book.more").tap()
            XCTAssertTrue(menuItem("book.timeline", "Timeline").waitForExistence(timeout: 8))
            XCTAssertFalse(menuItem("book.world", "How This World Works").exists, "\(arguments)")
            app.terminate()
        }
    }

    // MARK: Still open

    func testStillOpenInCatchUp() {
        launch(["-notebook", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        showBookControls()
        sleep(2)
        wait("book.catchup").tap()
        wait("catchup.list")
        sleep(1)
        if !pad { XCTAssertLessThan(app.navigationBars["Catch Up"].frame.minY, app.frame.height * 0.2, "open at its full height") }
        scrollTo("question.q5")
        everySide("open-01-catch-up") { named in assertClose("question.q5.raised", named) }
        XCTAssertTrue(scrollTo("questions.all").label.contains("4"), "all of them are a tap away")
        XCTAssertFalse(element("question.q2").exists, "Catch Up has the newest three")
        element("questions.all").tap()
        wait("questions.list")
        sleep(1)
        everySide("open-02-all")
        XCTAssertTrue(element("question.q2").exists)
        XCTAssertFalse(element("question.q1").exists, "the answered ones are folded away")
        scrollTo("questions.answered").tap()
        scrollTo("question.q1.answered")
        XCTAssertTrue(element("question.q1.raised").exists, "where it was asked and where it was answered")
        everySide("open-03-answered") { named in
            let answered = element("question.q1.answered").frame, raised = element("question.q1.raised").frame
            XCTAssertEqual(answered.midY, raised.midY, accuracy: 3, "\(named): short names stand on one line")
            XCTAssertGreaterThanOrEqual(raised.minX, answered.maxX, named)
        }
        scrollTo("question.q1.answered").tap()
        XCTAssertTrue(wait("ask.back", 25).exists, "a look, with the way back")
        waitForBookPage("Part 1")
        sleep(1)
        snap("open-04-passage")
    }

    /// A finished book: what it never answers is said to be left open, in Catch Up and on its own page.
    func testWhatTheBookLeavesOpen() {
        launch(["-notebook"])
        openBookPage("b-2")
        sleep(2)
        scrollTo("bookdetail.catchUp").tap()
        wait("catchup.list")
        scrollTo("question.q8")
        XCTAssertEqual(element("questions.left").label, "The book leaves this open")
        everySide("open-05-left") { named in assertClose("question.q8.raised", named) }
        scrollTo("questions.all").tap()
        wait("questions.list")
        sleep(1)
        XCTAssertEqual(wait("questions.left").label, "The book leaves this open")
        XCTAssertTrue(element("question.q8").exists)
        XCTAssertTrue(element("questions.answered").exists, "the answered ones are folded away under it")
        everySide("open-06-left-all")
    }

    /// Where a question was raised stands right under it, and can be tapped all the same.
    private func assertClose(_ place: String, _ named: String) {
        let link = wait(place).frame
        XCTAssertGreaterThanOrEqual(link.height, 43.5, "\(named): as tall as a finger")
        let question = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '?'")).allElementsBoundByIndex.map { $0.frame }
            .filter { $0.minY < link.midY && $0.maxY > link.minY - 20 }.max { $0.maxY < $1.maxY }
        guard let question else { return XCTFail("\(named): no question over \(place)") }
        XCTAssertLessThan(link.midY - question.maxY, 20, "\(named): no empty space between them")
    }

    func testStillOpenSwitchedOff() {
        launch(["-notebook", "-aiOff", "openQuestions,world"])
        openBookPage()
        openReader()
        showBookControls()
        sleep(2)
        wait("book.catchup").tap()
        wait("catchup.list")
        sleep(1)
        XCTAssertFalse(element("catchup.open").exists)
        for _ in 0..<4 { app.swipeUp() }
        XCTAssertFalse(element("catchup.open").exists)
    }

    // MARK: Good places to stop

    /// Pages from here to the stop named at the foot; 0 is this page.
    private func pagesToStop(_ label: String, _ what: String, unit: String = "page") -> Int? {
        if label.hasSuffix("Good stop on this \(unit)") { return 0 }
        guard let from = label.range(of: "Good stop in "), let n = Int(label[from.upperBound...].prefix { $0.isNumber }) else {
            XCTFail("\(what): \(label)")
            return nil
        }
        XCTAssertTrue(label.hasSuffix(n == 1 ? "1 \(unit)" : "\(n) \(unit)s"), "\(what), and nothing else is said of it: \(label)")
        return n
    }

    private func pageForward() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4)))
        sleep(2)
    }

    private func pageBack() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4)))
        sleep(2)
    }

    /// In the page's foot, one less with each page turned, counted anew in another size, and gone with its switch.
    private func turn(_ wide: Bool) { XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait }
    private func tries(_ row: XCUIElement, _ named: String) -> String {
        guard row.waitForExistence(timeout: 8) else { return "\(named): none" }
        let inner = row.switches.firstMatch, on: XCUIElement = inner.exists ? inner : row
        var worked = 0
        for i in 0..<6 {
            let before = row.value as? String
            if i < 3 { on.tap() } else { on.press(forDuration: 0.12) }
            usleep(800_000)
            if row.value as? String != before { worked += 1 }
        }
        return "\(named) \(on.frame): \(worked)/6"
    }
    func testDiagBare() {
        var told: [String] = []
        for wide in [false, true] {
            turn(wide); launch(["-switchProbe", "-switchBare"]); turn(wide); sleep(3)
            for id in ["probe.bare", "probe.swiftui"] { told.append(tries(app.switches[id].firstMatch, "\(id) \(wide ? "wide" : "tall")")) }
            snap("bare-\(wide)")
            told.append(perf.components(separatedBy: "keys: ").last ?? "")
        }
        XCTFail("DIAG " + told.joined(separator: " | "))
    }
    func testDiagDisplay() {
        var told: [String] = []
        for wide in [false, true] {
            turn(wide); launch(["-switchProbe"]); turn(wide)
            tab("Settings").tap(); sleep(2)
            app.staticTexts["Display & Theme"].firstMatch.tap(); sleep(2)
            told.append(tries(app.switches["Blur sensitive covers"].firstMatch, wide ? "display wide" : "display tall"))
            told.append(perf.components(separatedBy: "keys: ").last ?? "")
        }
        XCTFail("DIAG " + told.joined(separator: " | "))
    }
    func testDiagPanel() {
        var told: [String] = []
        turn(true); launch(["-switchProbe", "-castDemo", "-notebook", "-aiOff", "timeline"]); turn(true)
        openBookPage(); openReader(); showBookControls()
        wait("book.settings").tap(); wait("settings.mode"); sleep(1)
        let row = scrollTo("Justify")
        told.append(tries(row.elementType == .switch ? row : app.switches["Justify"].firstMatch, "justify wide"))
        told.append(tries(app.switches["Swipe to turn pages"].firstMatch, "swipe wide"))
        closeReaderSettings(); sleep(1)
        told.append(perf.components(separatedBy: "keys: ").last ?? "")
        XCTFail("DIAG " + told.joined(separator: " | "))
    }

    private func deep(_ wide: Bool, larger: Bool, _ extra: [String] = []) {
        var told: [String] = []
        turn(wide); launch(["-switchProbe", "-castDemo", "-notebook", "-aiOff", "timeline", "-readerTheme", "sepia"] + extra); turn(wide)
        openBookPage(); openReader(); showBookControls()
        wait("book.settings").tap(); wait("settings.mode"); sleep(1)
        if larger { for _ in 0..<3 { wait("settings.larger").tap() } }
        told.append(tries(app.switches["Justify"].firstMatch, "justify"))
        _ = scrollTo("settings.stops"); sleep(1)
        told.append(tries(app.switches["Keep screen awake"].firstMatch, "awake"))
        let pop = app.popovers.firstMatch
        func nudge(_ from: CGFloat, _ to: CGFloat) {
            pop.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: from)).press(forDuration: 0.05, thenDragTo: pop.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
        }
        nudge(0.6, 0.68); told.append(tries(app.switches["Keep screen awake"].firstMatch, "awake, a little down"))
        sleep(6); told.append(tries(app.switches["Margin notes"].firstMatch, "margin after a rest"))
        snap("deep")
        for _ in 0..<4 where !app.switches["Justify"].firstMatch.isHittable { app.popovers.firstMatch.swipeDown() }
        told.append(tries(app.switches["Justify"].firstMatch, "justify again"))
        closeReaderSettings(); sleep(1)
        told.append(perf.components(separatedBy: "keys: ").last ?? "")
        XCTFail("DIAG " + told.joined(separator: " | "))
    }
    /// What the app's main thread does while a switch far down the panel is tapped, and whether longer presses work.
    func testDeepSample() {
        launch(["-switchProbe", "-castDemo", "-notebook", "-aiOff", "timeline", "-readerTheme", "sepia"])
        openBookPage(); openReader(); showBookControls()
        wait("book.settings").tap(); wait("settings.mode"); sleep(1)
        _ = scrollTo("settings.stops"); sleep(3)
        let row = app.switches["Keep screen awake"].firstMatch
        let inner = row.switches.firstMatch, on: XCUIElement = inner.exists ? inner : row
        var told: [String] = []
        func count(_ named: String, _ times: Int, _ hold: Double) {
            var worked = 0
            for _ in 0..<times {
                let before = row.value as? String
                on.press(forDuration: hold); usleep(800_000)
                if row.value as? String != before { worked += 1 }
            }
            told.append("\(named): \(worked)/\(times)")
        }
        count("tap 0.07", 6, 0.07)
        for _ in 0..<4 where !app.switches["Justify"].firstMatch.isHittable { app.popovers.firstMatch.swipeDown() }
        sleep(1)
        told.append(tries(app.switches["Justify"].firstMatch, "justify"))
        closeReaderSettings(); sleep(1)
        told.append(perf.components(separatedBy: "keys: ").last ?? "")
        XCTFail("DIAG " + told.joined(separator: " | "))
    }
    func testDeepWide() { deep(true, larger: false) }
    func testDeepWideLarger() { deep(true, larger: true) }
    func testDeepTall() { deep(false, larger: false) }
    func testDeepNoGuide() { deep(false, larger: false, ["-noGuide"]) }
    func testDeepNoMenus() { deep(false, larger: false, ["-noMenus"]) }
    func testDeepNoSurface() { deep(false, larger: false, ["-noSurface"]) }

    func testGoodPlacesToStop() {
        for wide in pad ? [false, true] : [false] {
            XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
            launch(["-castDemo", "-notebook", "-aiOff", "timeline", "-readerTheme", wide ? "dark" : "sepia"])
            XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
            let named = wide ? "-l" : ""
            openBookPage()
            openReader()
            hideBookControls()
            let line = wait("book.stop", 25)
            XCTAssertTrue(element("book.pagesLeft").label.hasSuffix("in chapter"), "beside the pages left")
            XCTAssertGreaterThan(line.frame.minX, element("book.pagesLeft").frame.maxX - 1)
            XCTAssertGreaterThan(line.frame.minY, app.frame.height * 0.9, "in the margin under the text")
            snap("stop-01-foot\(named)")
            // Turned until a page without a stop on it, then one page nearer to it.
            var ahead = pagesToStop(line.label, "the foot")
            for _ in 0..<6 where ahead == 0 && element("book.stop").exists {
                pageForward()
                ahead = element("book.stop").exists ? pagesToStop(element("book.stop").label, "after a turn") : nil
            }
            if let before = ahead, before > 0 {
                pageForward()
                XCTAssertEqual(pagesToStop(wait("book.stop").label, "a page on"), before - 1, "one page nearer")
                snap("stop-02-nearer\(named)")
            }
            // On the chapter's last pages there may be none ahead: that is as it should be, so back to one.
            for _ in 0..<3 where !element("book.stop").exists { pageBack() }
            wait("book.stop")
            showBookControls()
            XCTAssertTrue(wait("book.progress").label.contains("Good stop"), "with the controls too: \(element("book.progress").label)")
            snap("stop-03-controls\(named)")

            wait("book.settings").tap()
            wait("settings.mode")
            for _ in 0..<3 { wait("settings.larger").tap() }
            closeReaderSettings()
            sleep(3)
            hideBookControls()
            if element("book.stop").waitForExistence(timeout: 6) { _ = pagesToStop(element("book.stop").label, "in a larger size") }
            snap("stop-04-larger\(named)")

            showBookControls()
            wait("book.settings").tap()
            wait("settings.mode")
            let row = scrollTo("settings.stops")
            // Half under the popover's lower edge it counts as in reach, but a tap there does nothing.
            let panel = app.popovers.firstMatch
            for _ in 0..<4 where panel.exists && row.frame.maxY > panel.frame.maxY - 60 {
                panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                    .press(forDuration: 0.05, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)))
                sleep(1)
            }
            snap("stop-05-switch\(named)")
            // A tap can get lost, with nothing on the screen moving: once more, as a person would.
            for _ in 0..<2 where (row.value as? String) != "0" {
                let inner = row.switches.firstMatch
                if inner.exists { inner.tap() } else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap() }
                sleep(2)
            }
            XCTAssertEqual(row.value as? String, "0", "the switch itself is off\(named)")
            closeReaderSettings()
            hideBookControls()
            XCTAssertTrue(wait("book.pagesLeft").exists)
            XCTAssertFalse(element("book.stop").exists, "switched off")
            app.terminate()
        }
    }

    /// Scrolled text has no margin for it: there it is with the controls, and nothing lies over the page.
    func testGoodPlacesToStopWhenScrolling() {
        launch(["-castDemo", "-notebook", "-aiOff", "timeline"])
        openBookPage()
        openReader()
        showBookControls()
        wait("book.settings").tap()
        wait("settings.mode")
        app.buttons["Scroll"].tap()
        sleep(1)
        closeReaderSettings()
        waitForBookPage()
        showBookControls()
        let said = expectation(for: NSPredicate(format: "label CONTAINS 'Good stop'"), evaluatedWith: element("book.progress"))
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: 12), .completed, element("book.progress").label)
        _ = pagesToStop(element("book.progress").label, "scrolling", unit: "screen")
        snap("stop-06-scrolling")
        hideBookControls()
        XCTAssertFalse(element("book.stop").exists, "nothing over the text")
        snap("stop-07-scrolling-page")
    }
}
