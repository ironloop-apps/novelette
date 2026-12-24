import XCTest

/// The server's AI book tools against the sample server: tags on the book page, recaps in the
/// contents, "previously on" after a break, Who's Who from the reader's menu, and every state
/// where there is nothing to show (nothing written yet, server unreachable, feature off).
final class BookAITours: ScreenshotTests {
    private func openBookPage() {
        showBooksShelf()
        wait("book.b-1").tap()
        wait("bookdetail.title")
        sleep(1) // the detail (with its tags) arrives after the page
    }

    private func openReader() {
        wait("bookdetail.read").tap()
        // WebKit's page process can take tens of seconds to start on a loaded CI simulator.
        XCTAssertTrue(app.webViews.descendants(matching: .any)["Part 2"].waitForExistence(timeout: 40), "book content should render")
        wait("book.page")
    }

    /// The reader's bars: a tap high on the page, clear of the card at its foot.
    private func showBookControls() {
        if !element("book.close").exists { tapAt(0.5, 0.3) }
        wait("book.close")
    }

    private func menuItem(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func anyText(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Done on iPhone; a tap outside the popover on iPad. A search hides the sheet's title bar
    /// on iPhone, so it is ended first.
    private func closePanel(_ marker: String, title: String) {
        for _ in 0..<3 where element(marker).exists {
            if app.popovers.firstMatch.exists { dismissPopover(); sleep(1); continue }
            let done = app.navigationBars[title].buttons["Done"]
            if done.exists && done.isHittable { done.tap(); sleep(1); continue }
            // An active search hides the sheet's Done; its own close (×) or Cancel ends it first.
            // The reader's close button is never the one meant here.
            let ends = app.buttons.matching(NSPredicate(format: "label IN %@ AND identifier != 'book.close'", ["Cancel", "close", "Close"]))
            for i in 0..<ends.count where ends.element(boundBy: i).isHittable {
                ends.element(boundBy: i).tap()
                break
            }
            sleep(1)
        }
        XCTAssertTrue(element(marker).waitForNonExistence(timeout: 4), "\(title) closes")
    }

    private func closeReader() {
        showBookControls()
        let web = wait("book.web")
        wait("book.close").tap()
        XCTAssertTrue(web.waitForNonExistence(timeout: 5), "the close button closes the book")
    }

    /// Back after five days: tags on the page, recaps in Go To, the card on opening, and
    /// Who's Who from the menu, searchable and only as far as the reader has got.
    func testPreviouslyOnAndWhosWho() {
        launch(["-aiGap"])
        openBookPage()
        XCTAssertTrue(wait("bookdetail.tags").exists, "the book page shows its AI tags")
        XCTAssertTrue(element("bookdetail.notes").exists, "and its content notes")
        XCTAssertTrue(anyText(containing: "Tagged by AI").exists, "the tags say they are AI-written")
        snap("ai-01-book-page-tags")

        wait("bookdetail.goto").tap()
        let recap = wait("contents.recap.nav-0")
        XCTAssertFalse(element("contents.recap.nav-1").exists, "the section being read has no recap")
        XCTAssertFalse(element("contents.recaptext.nav-0").exists, "recaps start folded")
        recap.tap()
        let text = wait("contents.recaptext.nav-0")
        XCTAssertTrue(text.label.contains("Summarized by AI"), "an open recap says it is AI-written: \(text.label)")
        sleep(1)
        snap("ai-02-goto-recap-open")
        closePanel("contents.nav-0", title: "Contents")

        openReader()
        let card = wait("previously.card", 15)
        XCTAssertTrue(element("previously.text").label.contains("cold city"), "the card shows the stitched paragraph")
        XCTAssertTrue(element("previously.model").label.contains("Claude"), "the card names the model: \(element("previously.model").label)")
        // A short recap makes a short card: it hugs its text instead of filling its maximum.
        XCTAssertLessThan(card.frame.height, app.frame.height * 0.4, "the card is \(card.frame.height) of \(app.frame.height) tall")
        sleep(1)
        snap("ai-03-previously-on-return")
        // One tap on the page puts it away, and does only that.
        tapAt(0.5, 0.3)
        XCTAssertTrue(card.waitForNonExistence(timeout: 3), "a tap on the page closes the card")
        XCTAssertFalse(element("book.close").exists, "the tap that closed the card did not also bring up the bars")

        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Who's Who").waitForExistence(timeout: 3), "the reader's menu offers Who's Who")
        XCTAssertTrue(menuItem("Previously On").isEnabled, "and Previously On")
        sleep(1)
        snap("ai-04-reader-menu")
        menuItem("Who's Who").tap()
        XCTAssertTrue(wait("who.item.Wren Halloway").exists, "names from finished sections are listed")
        XCTAssertFalse(element("who.item.The lamplighters").exists, "a name first met in the section being read stays hidden")
        sleep(1)
        snap("ai-05-whos-who")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText("bells")
        XCTAssertTrue(wait("who.item.The lower-town bells").exists, "search finds a name")
        XCTAssertFalse(element("who.item.Wren Halloway").exists, "search narrows the list")
        snap("ai-06-whos-who-search")
        search.typeText("zz")
        let none = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No Results'")).firstMatch
        XCTAssertTrue(none.waitForExistence(timeout: 3), "a search with no matches says so")
        snap("ai-07-whos-who-no-results")
        closePanel("who.list", title: "Who's Who")
    }

    /// Who's Who over a sepia page in a dark app, pulled from half to full height: recorded to
    /// see the move (a phone showed it jumping and changing colour at full height).
    func testWhosWhoFullHeightInSepia() {
        launch(["-readerTheme", "sepia"])
        openBookPage()
        openReader()
        if element("previously.card").waitForExistence(timeout: 5) { tapAt(0.5, 0.3); sleep(1) }
        showBookControls()
        wait("book.more").tap()
        menuItem("Who's Who").tap()
        let list = wait("who.list")
        sleep(2)
        print("who: half \(list.frame)")
        snap("ai-08-whos-who-half")
        let grabber = app.navigationBars["Who's Who"]
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        sleep(2)
        print("who: full \(list.frame)")
        snap("ai-09-whos-who-full")
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        sleep(2)
        print("who: back to half \(list.frame)")
        snap("ai-10-whos-who-half-again")
    }

    /// Every sheet a book opens, over a sepia page in a dark app, at half and at full height:
    /// its surface stays the page's colour (it turned white at full height on a phone).
    func testEverySheetStaysSepiaAtFullHeight() throws {
        launch(["-readerTheme", "sepia"])
        openBookPage()
        openReader()
        if element("previously.card").waitForExistence(timeout: 5) { tapAt(0.5, 0.3); sleep(1) }
        let sheets: [(title: String, open: () -> Void)] = [
            ("Reading", { self.wait("book.settings").tap() }),
            ("Contents", { self.wait("book.contents").tap() }),
            ("Ask the Book", { self.wait("book.more").tap(); self.menuItem("Ask the Book").tap() }),
            ("Find in Book", { self.wait("book.more").tap(); self.menuItem("Find in Book").tap() }),
            ("Who's Who", { self.wait("book.more").tap(); self.menuItem("Who's Who").tap() }),
        ]
        for (i, sheet) in sheets.enumerated() {
            showBookControls()
            sheet.open()
            let bar = app.navigationBars[sheet.title]
            XCTAssertTrue(bar.waitForExistence(timeout: 5), "\(sheet.title) opens")
            try XCTSkipIf(app.popovers.firstMatch.exists, "iPad shows popovers, which have one height")
            sleep(1)
            snap("sepia-\(i)-half")
            assertSepia(under: bar, "\(sheet.title) at half height")
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.04)))
            sleep(2)
            XCTAssertLessThan(bar.frame.minY, app.frame.height * 0.2, "\(sheet.title) is at full height")
            snap("sepia-\(i)-full")
            assertSepia(under: bar, "\(sheet.title) at full height")
            bar.buttons["Done"].tap()
            XCTAssertTrue(bar.waitForNonExistence(timeout: 4), "\(sheet.title) closes")
        }
    }

    /// The sheet's own surface, read off the screen in its left margin, is warm (red well over
    /// blue), as sepia is; white and glass are not.
    private func assertSepia(under bar: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let image = app.screenshot().image.cgImage else { return XCTFail("no picture", file: file, line: line) }
        // The keyboard's own keys are white and not ours.
        let keys = app.keyboards.firstMatch
        let end = keys.exists ? keys.frame.minY : app.frame.maxY
        let white = whiteShare(of: image, from: bar.frame.minY / app.frame.height, to: end / app.frame.height)
        XCTAssertLessThan(white, 0.05, "\(what): \(Int(white * 100))% of it is white, not the page's colour", file: file, line: line)
        let scale = CGFloat(image.width) / app.frame.width
        for y in [bar.frame.midY, min(bar.frame.maxY + 160, end - 60), end - (keys.exists ? 60 : 24)] {
            let spot = CGRect(x: (bar.frame.minX + 11) * scale, y: y * scale, width: 2, height: 2)
            var rgba = [UInt8](repeating: 0, count: 4)
            guard let cut = image.cropping(to: spot) else { return XCTFail("no pixel", file: file, line: line) }
            rgba.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(cut, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(Int(rgba[0]) - Int(rgba[2]), 15, "\(what) is sepia at y \(Int(y)), not \(rgba)", file: file, line: line)
        }
    }

    /// How much of the screen below a height is plain white (a selected segment is; a card must not be).
    private func whiteShare(of image: CGImage, from top: CGFloat, to bottom: CGFloat) -> Double {
        let side = 100
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let first = min(side - 1, max(0, Int(top * CGFloat(side))))
        let last = min(side, max(first + 1, Int(bottom * CGFloat(side))))
        var white = 0
        for i in stride(from: first * side * 4, to: last * side * 4, by: 4) where bytes[i] > 248 && bytes[i + 1] > 248 && bytes[i + 2] > 246 { white += 1 }
        return Double(white) / Double((last - first) * side)
    }

    /// The chapter reader's own sheets: the chapter list and the reading settings.
    func testChapterReaderSheetsStaySepia() throws {
        launch(["-readerTheme", "sepia"])
        openFirstNovel()
        wait("novel.read").tap()
        wait("reader.state")
        for (i, sheet) in [("reader.chapters", "Chapters"), ("reader.settings", "Reading")].enumerated() {
            sleep(1)
            if !element(sheet.0).exists { tapAt(0.5, 0.5) }
            wait(sheet.0).tap()
            let bar = app.navigationBars[sheet.1]
            XCTAssertTrue(bar.waitForExistence(timeout: 5), "\(sheet.1) opens")
            try XCTSkipIf(app.popovers.firstMatch.exists, "iPad shows popovers")
            if bar.frame.minY > app.frame.height * 0.2 {
                bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                    .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.04)))
            }
            sleep(2)
            snap("sepia-novel-\(i)")
            assertSepia(under: bar, sheet.1)
            bar.buttons["Done"].tap()
            XCTAssertTrue(bar.waitForNonExistence(timeout: 4), "\(sheet.1) closes")
        }
    }

    /// The reader's controls stay while their own menu is open, and hide by themselves after it.
    func testControlsStayWhileTheirMenuIsOpen() {
        launch(["-readerAutoHide", "3.5"])
        openBookPage()
        openReader()
        sleep(5)
        if !element("book.more").exists { tapAt(0.5, 0.3) }
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Who's Who").waitForExistence(timeout: 3))
        sleep(6)
        snap("ai-16-menu-held-open")
        XCTAssertTrue(menuItem("Who's Who").exists, "the menu is still open")
        tapAt(0.5, 0.75) // closes the menu
        XCTAssertTrue(menuItem("Who's Who").waitForNonExistence(timeout: 3), "the menu closes")
        // An open menu hides everything else from the test, so this is seen once it has closed.
        XCTAssertTrue(element("book.more").waitForExistence(timeout: 1), "the controls it hung from are still there")
        XCTAssertTrue(element("book.close").waitForNonExistence(timeout: 9), "the controls then hide by themselves")
        tapAt(0.5, 0.3)
        XCTAssertTrue(element("book.more").waitForExistence(timeout: 2), "and come back whole")
        snap("ai-17-controls-back")
    }

    /// Back from a section's first page is the last page of the one before it.
    func testBackFromASectionStartOpensItsLastPage() {
        launch()
        openBookPage()
        openReader()
        sleep(3)
        func place() -> (page: Int, count: Int, text: String) {
            let e = element("book.page"), n = e.label.split(separator: " ").compactMap { Int($0) }
            return (n.first ?? 0, n.last ?? 0, e.label + " " + ((e.value as? String) ?? ""))
        }
        func back() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)))
            sleep(2)
        }
        for _ in 0..<12 where place().page > 1 { back() }
        XCTAssertEqual(place().page, 1, "at the section's first page: \(place().text)")
        back()
        sleep(5) // the fonts have arrived and the page has settled
        let now = place()
        snap("ai-15-back-into-last-page")
        XCTAssertGreaterThan(now.count, 1, now.text)
        XCTAssertEqual(now.page, now.count, "the previous section opens at its last page: \(now.text)")
        back()
        XCTAssertEqual(place().page, now.count - 1, "and back again is the page before that: \(place().text)")
    }

    /// Previously On from the menu at any time (turning the page puts it away), recaps in the
    /// reader's contents, and the AI settings.
    func testMenuRecapsAndSettings() {
        launch()
        openBookPage()
        openReader()
        sleep(3)
        XCTAssertFalse(element("previously.card").exists, "a book read recently opens without the card")

        showBookControls()
        wait("book.more").tap()
        menuItem("Previously On").tap()
        let card = wait("previously.card")
        sleep(1)
        snap("ai-08-previously-from-menu")
        // Reading on (a drag to the next page) puts it away.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4)))
        XCTAssertTrue(card.waitForNonExistence(timeout: 8), "turning the page puts the card away [\(element("book.page").label)]")

        showBookControls()
        wait("book.contents").tap()
        wait("contents.recap.nav-0").tap()
        XCTAssertTrue(wait("contents.recaptext.nav-0").exists, "the recap opens in place")
        XCTAssertFalse(element("contents.recap.nav-2").exists, "no recap for a section not yet read")
        sleep(1)
        snap("ai-09-reader-contents-recap")
        closePanel("contents.nav-0", title: "Contents")
        closeReader()

        tab("Settings").tap()
        scrollTo("settings.ai").tap()
        XCTAssertTrue(wait("ai.server").label.contains("Claude") || anyText(containing: "Claude").exists, "settings name the server's model")
        sleep(1)
        snap("ai-10-settings")
    }

    /// The server has the feature on but has written nothing for this book yet: no tags, no
    /// recaps, no card after a break, and the menu says when the tools will have something.
    func testNothingWrittenYet() {
        launch(["-aiState", "empty", "-aiGap"])
        openBookPage()
        sleep(1)
        XCTAssertFalse(element("bookdetail.tags").exists, "no tags row without tags")
        wait("bookdetail.goto").tap()
        wait("contents.nav-0")
        XCTAssertFalse(element("contents.recap.nav-0").exists, "no recap control without a recap")
        closePanel("contents.nav-0", title: "Contents")

        openReader()
        sleep(4)
        XCTAssertFalse(element("previously.card").exists, "no card when there is nothing to recap")
        showBookControls()
        wait("book.more").tap()
        let who = menuItem("Who's Who")
        XCTAssertTrue(who.waitForExistence(timeout: 3))
        XCTAssertFalse(who.isEnabled, "Who's Who waits for names")
        XCTAssertFalse(menuItem("Previously On").isEnabled, "Previously On waits for recaps")
        XCTAssertTrue(anyText(containing: "After the next AI run").exists, "the menu says when they will come")
        sleep(1)
        snap("ai-11-menu-nothing-yet")
    }

    /// The AI requests fail to connect: the tools say so instead of showing nothing or spinning.
    func testServerUnreachable() {
        launch(["-aiState", "offline"])
        openBookPage()
        openReader()
        sleep(2)
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Who's Who").waitForExistence(timeout: 3))
        XCTAssertFalse(menuItem("Who's Who").isEnabled)
        XCTAssertTrue(anyText(containing: "Can't reach the server").exists, "the menu says the server is out of reach")
        sleep(1)
        snap("ai-12-menu-unreachable")
    }

    /// The feature is off on the server: no AI anywhere, and Settings says why.
    func testFeatureOff() {
        launch(["-aiState", "off", "-aiGap"])
        openBookPage()
        XCTAssertFalse(element("bookdetail.tags").exists)
        openReader()
        sleep(3)
        XCTAssertFalse(element("previously.card").exists)
        showBookControls()
        XCTAssertFalse(element("book.more").exists, "no AI menu when the server has the feature off")
        snap("ai-13-reader-feature-off")
        closeReader()

        tab("Settings").tap()
        scrollTo("settings.ai").tap()
        XCTAssertTrue(wait("ai.server").label.contains("Off") || anyText(containing: "turned off on the server").exists,
                      "settings say the server has it off")
        sleep(1)
        snap("ai-14-settings-feature-off")
    }

    // MARK: Series, word explanations, shelves and Get it

    /// The Library reopens on the shelf it was left on (Novels or Books): waits for the switch, not a tile.
    private func showBooksShelf() {
        wait("library.shelf", 10)
        app.segmentedControls.buttons["Books"].tap()
    }

    private func openBook(_ id: String) {
        showBooksShelf()
        // Below the shelves on a phone: scrolled to.
        scrollTo("book.\(id)").tap()
        wait("bookdetail.title")
        sleep(1)
    }

    /// A series' second book: the story so far on its page, in its own sheet book by book, offered
    /// when the book is opened for the first time, and in the reader's menu.
    func testStorySoFar() {
        launch(["-aiBooks"])
        openBook("b-3")
        let row = wait("bookdetail.story")
        XCTAssertTrue(row.label.contains("Summarized by AI"), "the row says it is AI-written: \(row.label)")
        snap("x-01-book-page-story-row")
        row.tap()
        XCTAssertTrue(wait("story.text").label.contains("Gull Rock"), "the combined story so far shows first")
        sleep(1)
        snap("x-02-story-so-far")
        wait("story.volume.b-1").tap()
        XCTAssertTrue(wait("story.volume.text").label.contains("Who's who"), "each earlier book has its own recap")
        sleep(1)
        snap("x-03-earlier-book-recap")
        app.navigationBars.buttons.firstMatch.tap()
        closePanel("story.done", title: "The Story So Far")
        // The first book of the series has nothing before it.
        app.navigationBars.buttons.firstMatch.tap()
        openBook("b-1")
        XCTAssertFalse(element("bookdetail.story").exists, "the first book has no story so far")
        app.navigationBars.buttons.firstMatch.tap()

        openBook("b-3")
        openReader()
        let offer = wait("seriesoffer.card", 15)
        sleep(1)
        snap("x-04-series-offer-on-open")
        wait("seriesoffer.read").tap()
        XCTAssertTrue(offer.waitForNonExistence(timeout: 3), "the offer goes once taken up")
        XCTAssertTrue(wait("story.text").exists, "the offer opens the story so far")
        closePanel("story.done", title: "The Story So Far")
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("Story So Far").waitForExistence(timeout: 3), "the reader's menu has the story so far")
        XCTAssertTrue(menuItem("Story So Far").isEnabled)
        sleep(1)
        snap("x-05-reader-menu-story")
    }

    /// Nothing written yet: the story row says so and can't be opened, and empty shelves are hidden.
    func testStorySoFarPendingAndNoShelves() {
        launch(["-aiBooks", "-aiState", "empty"])
        showBooksShelf()
        wait("book.b-1")
        sleep(2)
        XCTAssertFalse(element("shelf.next").exists, "an empty shelf is hidden")
        XCTAssertFalse(element("shelf.discover").exists)
        snap("x-06-books-no-shelves")
        openBook("b-3")
        let row = wait("bookdetail.story")
        XCTAssertTrue(row.label.contains("Being written"), "the row says the recap is coming: \(row.label)")
        XCTAssertFalse(row.isEnabled, "nothing to open yet")
        snap("x-07-story-row-pending")
    }

    private func saveWordFromDictionary() {
        tab("Settings").tap()
        scrollTo("settings.dictionaries").tap()
        wait("dictionaries.install.sample-en").tap()
        XCTAssertTrue(wait("dictionaries.installed.sample-en", 10).exists, "the dictionary installs")
        let field = wait("dictionaries.lookup")
        field.tap()
        field.typeText("burning\n")
        wait("lookup.save").tap()
        app.navigationBars.buttons["Done"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        scrollTo("settings.wordbank").tap()
    }

    /// A saved word goes to the server and comes back explained; the explanation shows on its page.
    func testWordExplanation() {
        launch()
        saveWordFromDictionary()
        let entry = wait("wordbank.entry.burning")
        // The meaning arrives under the word once the server has explained it.
        let deadline = Date().addingTimeInterval(15)
        while !entry.label.contains("on fire") && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertTrue(entry.label.contains("on fire"), "the list shows the AI meaning: \(entry.label)")
        snap("x-08-wordbank-with-meaning")
        entry.tap()
        XCTAssertTrue(wait("word.meaning").label.contains("on fire"))
        XCTAssertTrue(element("word.hook").exists, "the memory hook shows")
        XCTAssertTrue(anyText(containing: "Explained by AI").exists, "the explanation says it is AI-written")
        sleep(1)
        snap("x-09-word-detail")
    }

    /// Not explained yet: the word's page says it's coming, without empty fields.
    func testWordExplanationPending() {
        launch(["-aiState", "empty"])
        saveWordFromDictionary()
        wait("wordbank.entry.burning").tap()
        XCTAssertTrue(wait("word.pending", 15).exists, "a word not yet explained says so")
        XCTAssertFalse(element("word.meaning").exists)
        sleep(1)
        snap("x-10-word-detail-pending")
    }

    /// Waits until the Get status reads `text`.
    @discardableResult
    private func waitForStatus(_ text: String, _ timeout: TimeInterval = 10) -> Bool {
        let status = element("get.status")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if status.exists && status.label == text { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("the Get status never read \(text): \(status.exists ? status.label : "none")")
        return false
    }

    /// The shelves above the Books grid, "Not Interested", and Get it from search to the book arriving.
    func testShelvesAndGetIt() {
        launch(["-aiBooks"])
        showBooksShelf()
        XCTAssertTrue(wait("shelf.next", 10).exists, "Next from Your Library shows")
        XCTAssertTrue(wait("shelf.discover").exists, "You Might Like shows")
        XCTAssertTrue(element("shelf.next.b-3").label.contains("The Lighthouse Years"), "each pick says why: \(element("shelf.next.b-3").label)")
        sleep(2)
        snap("x-11-books-shelves")
        element("shelf.next.b-5").press(forDuration: 1.2)
        let notInterested = app.buttons["Not Interested"]
        XCTAssertTrue(notInterested.waitForExistence(timeout: 3), "a pick can be turned down")
        snap("x-12-shelf-context-menu")
        let row = notInterested.frame
        notInterested.tap()
        sleep(1)
        // Which it is when this fails: the menu still open (the tap missed), or closed with the pick still there.
        print("NOT-INTERESTED: row \(row); menu still open after it: \(notInterested.exists)")
        snap("x-12b-after-not-interested")
        XCTAssertFalse(notInterested.exists, "choosing Not Interested closes the menu")
        XCTAssertTrue(element("shelf.next.b-5").waitForNonExistence(timeout: 3), "a turned-down pick leaves the shelf")

        element("shelf.discover.101").tap()
        wait("getsheet.get")
        XCTAssertTrue(element("getsheet.synopsis").exists, "the book's sheet shows its synopsis")
        sleep(1)
        snap("x-13-get-sheet")
        // Cancel while choosing a copy: the sheet stays the book's (a phone showed it turn blank grey).
        wait("getsheet.get").tap()
        wait("get.candidate.c3", 10)
        wait("get.cancel").tap()
        XCTAssertTrue(waitHittable(wait("getsheet.get")), "after Cancel the sheet offers Get again")
        XCTAssertTrue(element("getsheet.synopsis").exists, "and still shows the book")
        snap("x-13b-get-cancelled")
        wait("getsheet.get").tap()
        let epub = wait("get.candidate.c3", 10)
        let mobi = wait("get.candidate.c1")
        XCTAssertLessThan(epub.frame.minY, mobi.frame.minY, "EPUB copies come before other formats")
        sleep(1)
        snap("x-14-get-candidates")
        epub.tap()
        // Nothing downloads on the first tap: the copy's row asks, inline, for a second one.
        let download = wait("get.download", 3)
        XCTAssertTrue(download.exists, "picking a copy asks first")
        snap("x-15-get-confirm")
        download.tap()
        waitForStatus("Downloading on your seedbox")
        sleep(1)
        snap("x-16-get-sent")
        closePanel("getsheet.done", title: "The Glass Lantern")
        let active = wait("get.active")
        snap("x-17-books-active-get")
        active.tap()
        waitForStatus("In your library", 45)
        sleep(1)
        snap("x-18-get-available")
        wait("get.open").tap()
        XCTAssertTrue(wait("book.page", 40).exists, "Read Now opens the book")
    }

    /// Several books at once: a second Get while the first is on its way, one row counting them,
    /// and the list, where each has its own page.
    func testGetSeveralBooks() {
        launch(["-aiBooks"])
        showBooksShelf()
        wait("shelf.discover.102", 10).tap()
        wait("getsheet.get").tap()
        wait("get.candidate.c3", 10).tap()
        wait("get.download", 3).tap()
        waitForStatus("Downloading on your seedbox")
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.done").waitForNonExistence(timeout: 5))

        wait("shelf.discover.103").tap()
        XCTAssertTrue(waitHittable(wait("getsheet.get")), "another book can be fetched meanwhile")
        wait("getsheet.get").tap()
        wait("get.candidate.c3", 10)
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.done").waitForNonExistence(timeout: 5))

        let row = wait("get.active")
        XCTAssertTrue(row.label.contains("1 book on the way"), "the row counts them: \(row.label)")
        XCTAssertTrue(row.label.contains("1 to choose"), row.label)
        sleep(1)
        snap("x-30-several-row")
        row.tap()
        let second = wait("get.list.The Cartographer's Daughter")
        XCTAssertTrue(second.exists, "the list has both books")
        sleep(1)
        snap("x-31-several-list")
        second.tap()
        wait("get.candidate.c3").tap()
        wait("get.download", 3).tap()
        waitForStatus("Downloading on your seedbox")
        sleep(1)
        snap("x-32-several-page")
        app.navigationBars["The Cartographer's Daughter"].buttons.firstMatch.tap() // back to the list, where Done is
        wait("getstatus.done").tap()
        XCTAssertTrue(element("getstatus.done").waitForNonExistence(timeout: 5))
        XCTAssertTrue(wait("get.active").label.contains("2 books on the way"), element("get.active").label)
        snap("x-33-several-row-two")
    }

    /// See All on You Might Like: the picks, then the rest of the pool; filtered by source, and a
    /// book opens its sheet.
    func testDiscoverSeeAll() {
        launch(["-aiBooks"])
        showBooksShelf()
        wait("shelf.discover.all", 10).tap()
        XCTAssertTrue(wait("discover.row.101").exists, "the AI's picks lead")
        XCTAssertTrue(wait("discover.row.104").exists, "the rest of the pool follows")
        sleep(1)
        snap("x-19-discover-all")
        wait("discover.filter").tap()
        let byAuthor = app.buttons["More by Authors You Like"]
        XCTAssertTrue(byAuthor.waitForExistence(timeout: 3), "the filter offers the pool's sources")
        snap("x-20-discover-filter")
        byAuthor.tap()
        XCTAssertTrue(element("discover.row.101").waitForNonExistence(timeout: 3), "a source filter narrows the list")
        XCTAssertTrue(element("discover.row.104").exists)
        snap("x-21-discover-filtered")
        element("discover.row.104").tap()
        XCTAssertTrue(wait("getsheet.get").exists, "a book opens its sheet")
        wait("getsheet.done").tap()
        XCTAssertTrue(element("getsheet.get").waitForNonExistence(timeout: 3))
        // Last: on the simulator, ending a search (its × button) left the app never idle for the
        // test runner, though nothing on screen moved.
        wait("discover.filter").tap()
        app.buttons["All Sources"].tap()
        openSearch("Title or Author").typeText("Lune")
        XCTAssertTrue(wait("discover.row.105").exists, "search finds a book by its author")
        XCTAssertFalse(element("discover.row.101").exists, "and narrows the list")
        snap("x-19b-discover-search")
    }

    /// Get it when nothing is found, and when the server refuses another search.
    func testGetItUnhappy() {
        launch(["-aiBooks", "-getState", "notfound"])
        showBooksShelf()
        wait("shelf.discover.102", 10).tap()
        wait("getsheet.get").tap()
        waitForStatus("No copies found")
        XCTAssertTrue(wait("get.retry").exists, "a way to try again")
        sleep(1)
        snap("x-19-get-not-found")
        app.terminate()

        launch(["-aiBooks", "-getState", "ratelimit"])
        showBooksShelf()
        wait("shelf.discover.103", 10).tap()
        wait("getsheet.get").tap()
        XCTAssertTrue(wait("getsheet.error").label.contains("Too many searches"), "the limit is explained")
        sleep(1)
        snap("x-20-get-rate-limited")
    }
}
