import XCTest

/// The people of a book, one person's card wherever a person is tapped, and Catch Up. Runs on iPhone and iPad: the
/// card is a low sheet on one and a popover beside the word on the other. The sample casts name
/// their people in the text (SampleCast), and one woman the finished parts don't have.
final class PeopleTours: ScreenshotTests {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func openBookPage(_ id: String = "b-1") {
        wait("library.shelf", 10)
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

    private func pick(_ id: String, _ title: String) {
        showBookControls()
        // On iPad they have a button of their own.
        if id == "book.who", element("book.people").exists { element("book.people").tap(); return }
        wait("book.more").tap()
        let entry = menuItem(id, title)
        XCTAssertTrue(entry.waitForExistence(timeout: 4), "the menu has \(title)")
        entry.tap()
    }

    /// `-whoDemo` holds a name on the page as soon as that has settled, as a finger would.
    private func openTheCard(of name: String, _ more: [String] = []) {
        launch(["-castDemo", "-whoDemo", name] + more)
        openBookPage()
        wait("bookdetail.read").tap()
        wait("person.card", 60)
        sleep(2)
    }

    private func closeTheCard() {
        if app.popovers.firstMatch.exists { dismissPopover() } else { wait("person.close").tap() }
        XCTAssertTrue(element("person.card").waitForNonExistence(timeout: 5), "the card closes")
    }

    // MARK: The card

    /// A name held in the text: who it is, what they are to the others here, where they were last.
    func testACardForANameInTheText() {
        openTheCard(of: "Wren")
        XCTAssertEqual(wait("person.name").label, "Wren Halloway", "a part of a name finds the person")
        XCTAssertTrue(element("person.who").label.contains("mapmaker"))
        XCTAssertTrue(first("person.tie.").exists, "and what somebody on the page is to them")
        let last = wait("person.last", 15)
        XCTAssertTrue(last.label.contains("Last seen"), last.label)
        XCTAssertFalse(last.label.contains("burned every map"), "nothing of what comes later")
        XCTAssertEqual(app.popovers.firstMatch.exists, pad, "beside the word on iPad, a low sheet on iPhone")
        snap("people-01-card")

        // Its place opens to look, and the page left can be gone back to.
        last.tap()
        XCTAssertTrue(wait("ask.back", 20).exists, "the page kept is one tap away")
        sleep(2)
        snap("people-02-last-seen")
        wait("ask.back").tap()
        XCTAssertTrue(element("ask.back").waitForNonExistence(timeout: 5))
        waitForBookPage()
    }

    /// Somebody first met in this part, which nobody has written about yet: the text itself says.
    func testSomebodyNewInThisChapter() {
        openTheCard(of: "Maren")
        let first = wait("person.first", 15)
        XCTAssertTrue(first.label.contains("First named"), first.label)
        XCTAssertTrue(first.label.contains("barrow of eels"), "with the sentence: \(first.label)")
        XCTAssertTrue(element("person.explain").exists, "the words can be explained")
        XCTAssertFalse(element("person.map").exists, "nobody new is on the map")
        snap("people-03-somebody-new")
        wait("person.ask").tap()
        XCTAssertEqual(wait("ask.field", 10).value as? String, "Who is Maren?", "the question is ready to send")
        assertToolSheet("Ask from a card")
        snap("people-04-asked")
        wait("ask.done").tap()
    }

    func testEveryMention() {
        openTheCard(of: "Wren")
        wait("person.mentions").tap()
        XCTAssertTrue(element("find.mentions").waitForExistence(timeout: 15), "it opens | \(perf)")
        XCTAssertTrue(element("find.mentions").label.contains("the latest first"))
        XCTAssertTrue(wait("find.result.0").label.contains("Wren"))
        sleep(1)
        // Find is a panel of its own there, with the page beside it.
        if pad { XCTAssertTrue(app.popovers.firstMatch.exists, "beside the page on iPad") }
        snap("people-05-mentions")
        element("find.result.0").tap()
        XCTAssertTrue(wait("ask.back", 20).exists, "a mention opens its page")
    }

    /// Four people of one name: asked, not guessed.
    func testASurnameOfSeveral() {
        openTheChoice()
        snap("people-06-several")
        wait("person.choose.Corin Halloway").tap()
        XCTAssertEqual(wait("person.name").label, "Corin Halloway")
        XCTAssertTrue(wait("person.last", 15).exists)
        sleep(1)
        snap("people-07-chosen")
        wait("person.back").tap()
        XCTAssertTrue(wait("person.choose.Wren Halloway").exists)
    }

    private func openTheChoice() {
        launch(["-castDemo", "-whoDemo", "Halloway"])
        openBookPage()
        wait("bookdetail.read").tap()
        wait("person.choose.Wren Halloway", 60)
        sleep(1)
    }

    func testTheCardInSepiaAndDark() {
        openTheCard(of: "Wren", ["-readerTheme", "sepia"])
        wait("person.last", 15)
        assertSepia(under: element("person.card"), "the card", inset: -9, below: -20)
        snap("people-08-card-sepia")
        if !pad {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)))
            sleep(1)
            snap("people-09-card-sepia-full")
        }
        app.terminate()
        openTheCard(of: "clerk", ["-readerTheme", "dark"])
        wait("person.last", 15)
        snap("people-10-card-dark")
        closeTheCard()
    }

    func testTheCardInLargeText() {
        openTheCard(of: "Wren", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        wait("person.last", 15)
        snap("people-11-card-large-text")
        closeTheCard()
    }

    // MARK: From the other places

    func testTheCardFromPeopleAndCatchUp() {
        launch(["-castDemo", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        pick("book.who", "People")
        wait("who.list", 10)
        scrollTo("who.item.The clerk").tap()
        XCTAssertTrue(wait("person.card", 8).exists, "a row opens the same card")
        XCTAssertTrue(wait("person.last", 15).exists)
        sleep(1)
        snap("people-12-card-from-people")
        assertSepia(under: app.navigationBars["The clerk"], "the card as a page")
        wait("person.last").tap()
        XCTAssertTrue(wait("ask.back", 20).exists, "and leads to the page")
        wait("ask.back").tap()
        waitForBookPage()

        openCatchUp()
        scrollTo("brief.part.0")
        scrollTo("brief.person.Maren Oakes")
        sleep(1)
        snap("people-13-scene-names")
        element("brief.person.Maren Oakes").tap()
        XCTAssertTrue(wait("person.first", 15).label.contains("barrow of eels"), "even somebody new")
        sleep(1)
        snap("people-14-card-from-catch-up")
    }

    /// From the book's page, for the saved place.
    func testTheCardFromTheBooksPage() {
        launch(["-castDemo"])
        openBookPage()
        wait("bookdetail.who").tap()
        wait("who.item.Wren Halloway", 15).tap()
        XCTAssertTrue(wait("person.card", 8).exists)
        XCTAssertTrue(wait("person.first", 15).exists, "the place it was first named, with the text on the device or without")
        sleep(1)
        snap("people-15-card-from-book-page")
        wait("person.first").tap()
        waitForBookPage(timeout: 60)
        XCTAssertTrue(wait("ask.back", 20).exists, "opened to look: the book's own page is kept")
    }

    // MARK: People

    /// Who is on this page first, then in this chapter; places on their own side.
    func testPeopleOnThisPageFirst() {
        launch(["-castDemo", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        pick("book.who", "People")
        XCTAssertTrue(wait("people.part.page", 10).label.contains("On This Page"))
        XCTAssertTrue(element("who.item.Wren Halloway").exists, "somebody on the page is at the top")
        sleep(1)
        snap("people-20-list")
        assertSepia(under: app.navigationBars["People"], "People")
        XCTAssertTrue(scrollTo("people.part.others").exists, "the others after the chapter's")
        scrollTo("people.side", up: true)
        app.segmentedControls.buttons["Places and Things"].firstMatch.tap()
        XCTAssertTrue(wait("who.item.The cold city").exists)
        XCTAssertFalse(element("who.item.Wren Halloway").exists, "places have their own side")
        sleep(1)
        snap("people-21-places")
        app.segmentedControls.buttons["People"].firstMatch.tap()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("hob")
        XCTAssertTrue(wait("who.item.The clerk").exists, "found by another name")
        snap("people-22-search")
    }

    /// The card stands next to the word it is about, wherever that is now, and not over it.
    private func assertBesideItsWord(file: StaticString = #filePath, line: UInt = #line) {
        let said = element("book.page").value as? String ?? ""
        let numbers = (said.components(separatedBy: " word=").last?.components(separatedBy: ";").first ?? "").split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 4 else { return XCTFail("no word is held: \(said)", file: file, line: line) }
        let word = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), card = element("person.card").frame
        XCTAssertFalse(card.intersects(word), "\(card) over \(word)", file: file, line: line)
        XCTAssertTrue(card.insetBy(dx: -50, dy: -50).intersects(word), "\(card) is nowhere near \(word)", file: file, line: line)
    }

    /// The iPad on its side, with two pages open: the card beside its word, People, somebody's page, the
    /// places, a way into the book and back, Catch Up and the menus.
    func testPeopleOnItsSide() throws {
        try XCTSkipUnless(pad, "an iPhone is read upright")
        openTheCard(of: "Wren", ["-readerTheme", "sepia"])
        turn(.landscapeLeft)
        if element("person.card").exists {
            assertBesideItsWord()
        } else {
            // Its word is on another page of the turned screen.
            app.terminate()
            launch(["-castDemo", "-whoDemo", "Wren", "-readerTheme", "sepia"])
            turn(.landscapeLeft)
            openBookPage()
            wait("bookdetail.read").tap()
            wait("person.card", 60)
            sleep(2)
        }
        XCTAssertTrue(app.popovers.firstMatch.exists, "beside the word")
        XCTAssertTrue(app.frame.contains(element("person.card").frame), "all of it on the screen")
        snap("people-30-side-card")
        dismissPopover()
        XCTAssertTrue(element("person.card").waitForNonExistence(timeout: 5))
        sleep(1)
        pick("book.who", "People")
        wait("people.part.page", 12)
        sleep(1)
        snap("people-31-side-list")
        assertSepia(under: app.navigationBars["People"], "People on its side")
        scrollTo("people.side", up: true)
        app.segmentedControls.buttons["Places and Things"].firstMatch.tap()
        XCTAssertTrue(wait("who.item.The cold city").exists)
        app.segmentedControls.buttons["People"].firstMatch.tap()
        scrollTo("who.item.The clerk").tap()
        wait("person.card", 8)
        XCTAssertTrue(wait("person.last", 15).exists)
        sleep(1)
        snap("people-32-side-person")
        wait("person.last").tap()
        wait("ask.back", 20).tap()
        waitForBookPage()
        openCatchUp()
        sleep(1)
        snap("people-33-side-catch-up")
        app.navigationBars["Catch Up"].buttons["Done"].tap()
        XCTAssertTrue(element("catchup.list").waitForNonExistence(timeout: 5))
        showBookControls()
        wait("book.more").tap()
        XCTAssertTrue(menuItem("book.castMap", "Cast Map").waitForExistence(timeout: 4))
        XCTAssertTrue(menuItem("book.finish", "Mark as Finished").isHittable, "the whole menu fits the screen")
        sleep(1)
        snap("people-34-side-menu")
    }

    /// Eighty people: the ones here are still the first.
    func testPeopleOfEighty() {
        launch(["-cast", "80", "-readerTheme", "dark"])
        openBookPage()
        openReader()
        pick("book.who", "People")
        wait("people.part.page", 10)
        sleep(1)
        snap("people-23-eighty-dark")
        wait("people.map").tap()
        waitForTheMap()
        wait("castmap.done").tap()
        XCTAssertTrue(wait("who.list", 6).exists, "over the list, which is still there")
    }

    /// Book two, before a chapter of it is finished: the people of the book before are known.
    func testPeopleFromTheBookBefore() {
        launch(["-aiBooks"])
        openBookPage("b-3")
        wait("bookdetail.read").tap()
        waitForBookPage()
        if element("seriesoffer.close").waitForExistence(timeout: 8) { element("seriesoffer.close").tap(); sleep(1) }
        pick("book.who", "People")
        XCTAssertTrue(wait("who.item.Wren Halloway", 12).exists, "somebody from book one")
        XCTAssertTrue(first("people.part.").exists)
        sleep(1)
        snap("people-24-from-the-book-before")
        element("who.item.Wren Halloway").tap()
        XCTAssertTrue(wait("person.book", 8).label.contains("Notes from a Lighthouse"), "and the card says from where")
        sleep(1)
        snap("people-25-card-from-the-book-before")
    }

    // MARK: Catch Up

    private func openCatchUp() {
        showBookControls()
        wait("book.catchup").tap()
        wait("catchup.list")
    }

    /// The last chapters at once, the scene while they are read; both lead on.
    func testCatchUp() {
        launch(["-castDemo", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        openCatchUp()
        XCTAssertTrue(wait("previously.text", 10).exists, "the recap is there at once")
        snap("catch-01-open")
        XCTAssertTrue(scrollTo("catchup.chapter.0").label.contains("still smoking"), "each chapter with its line")
        XCTAssertTrue(scrollTo("brief.part.0").exists, "then the scene")
        wait("brief.part.0", 25)
        sleep(1)
        snap("catch-02-scene")
        assertSepia(under: app.navigationBars["Catch Up"], "Catch Up")
        scrollTo("catchup.chapter.0", up: true).tap()
        XCTAssertTrue(wait("ask.back", 25).exists, "a chapter opens, and the page left is kept")
        XCTAssertFalse(element("catchup.list").exists)
        snap("catch-03-chapter")
        wait("ask.back").tap()
        waitForBookPage()
        openCatchUp()
        XCTAssertTrue(scrollTo("brief.part.0").exists, "the scene of this page isn't asked for again")
        // Closed with a drag down, like any sheet.
        let bar = app.navigationBars["Catch Up"]
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.98)))
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "a drag down closes it")
    }

    /// Back after a few days: two sentences and the way to more. After weeks: who matters, too.
    func testComingBack() {
        launch(["-castDemo", "-aiGap", "4"])
        openBookPage()
        wait("bookdetail.read").tap()
        wait("previously.card", 60)
        sleep(1)
        snap("catch-10-after-days")
        XCTAssertFalse(first("previously.person.").exists)
        wait("previously.more").tap()
        XCTAssertTrue(wait("catchup.list", 6).exists, "More is Catch Up")
        XCTAssertFalse(element("previously.card").exists)
        app.terminate()

        launch(["-castDemo", "-aiGap", "20", "-readerTheme", "dark"])
        openBookPage()
        wait("bookdetail.read").tap()
        wait("previously.card", 60)
        XCTAssertTrue(first("previously.person.").waitForExistence(timeout: 5), "who matters now")
        sleep(1)
        snap("catch-11-after-weeks")
        element("previously.person.The clerk").tap()
        XCTAssertEqual(wait("person.name", 8).label, "The clerk", "each is a way to their card")
        sleep(1)
        snap("catch-12-person")
        closeTheCard()
        app.terminate()

        launch(["-castDemo", "-aiGap", "1"])
        openBookPage()
        openReader()
        sleep(5)
        XCTAssertFalse(element("previously.card").exists, "after a night, nothing by itself")
    }

    func testCatchUpWithNothingYetOrOffline() {
        launch(["-aiState", "empty"])
        openBookPage()
        openReader()
        openCatchUp()
        // The scene comes while one looks, and moves what is under it.
        wait("brief.part.0", 20)
        XCTAssertTrue(scrollTo("catchup.chapters.waiting").exists, "it opens, and says why there is no recap")
        sleep(1)
        snap("catch-20-nothing-yet")
        app.terminate()
        launch(["-aiState", "offline"])
        openBookPage()
        openReader()
        openCatchUp()
        XCTAssertTrue(wait("brief.retry", 12).exists, "with a way to try again")
        XCTAssertTrue(scrollTo("ai.retry").exists)
        snap("catch-21-offline")
    }

    // MARK: The Cast Map

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    /// The iPad upright and on its side; an iPhone is read upright.
    private var sides: [UIDeviceOrientation] { pad ? [.portrait, .landscapeLeft] : [.portrait] }
    private func turn(_ side: UIDeviceOrientation) {
        guard XCUIDevice.shared.orientation != side else { return }
        XCUIDevice.shared.orientation = side
        sleep(3)
    }
    private func called(_ side: UIDeviceOrientation) -> String { side == .portrait ? "upright" : "side" }

    /// Taps and holds since a walk began: what it costs a reader.
    private var taps = 0
    private func tap(_ what: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(what.waitForExistence(timeout: 10), "\(what) is there", file: file, line: line)
        what.tap()
        taps += 1
        sleep(1)
    }

    private func openTheBook(_ args: [String]) {
        launch(args)
        openBookPage()
        openReader()
    }

    /// From the menu, right beside People.
    private func openMapFromMenu() {
        pick("book.castMap", "Cast Map")
        waitForTheMap()
    }

    private func openMapFromPeople() {
        pick("book.who", "People")
        wait("people.map", 12).tap()
        waitForTheMap()
    }

    private func waitForTheMap() {
        wait("castmap.everyone", 25)
        XCTAssertTrue(first("castmap.name.").waitForExistence(timeout: 15), "with people on it")
        sleep(2)
    }

    /// From the map to the page, or to the list it was opened over.
    private func closeMap() {
        wait("castmap.done").tap()
        XCTAssertTrue(element("castmap.done").waitForNonExistence(timeout: 5))
        sleep(1)
        if element("who.done").exists {
            element("who.done").tap()
            XCTAssertTrue(element("who.list").waitForNonExistence(timeout: 5))
        }
    }

    private var onTheMap: Int { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'castmap.name.'")).count }
    private func name(_ who: String) -> XCUIElement { element("castmap.name.\(who)") }
    /// Somebody's dot; under it, in the same frame, is their name where that is written.
    private func dot(_ who: String) -> CGPoint { let frame = name(who).frame; return CGPoint(x: frame.midX, y: frame.minY + 12) }
    private func at(_ p: CGPoint) -> XCUICoordinate { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.x, dy: p.y)) }

    private func choose(_ who: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(name(who).waitForExistence(timeout: 8), "\(who) is on the map", file: file, line: line)
        let card = element("castmap.card"), spot = dot(who)
        if card.exists, card.frame.contains(spot) {
            return XCTFail("\(who) at \(spot) lies under the card at \(card.frame): a tap there is the card's. Choose somebody it leaves clear", file: file, line: line)
        }
        at(spot).tap()
        taps += 1
        XCTAssertTrue(element("castmap.card").waitForExistence(timeout: 5), "a tap says who \(who) is", file: file, line: line)
        sleep(1)
    }

    /// The system's Back, on whichever page is on top.
    private func back(file: StaticString = #filePath, line: UInt = #line) {
        let button = backButton
        XCTAssertTrue(button.waitForExistence(timeout: 5), "there is a way back", file: file, line: line)
        XCTAssertLessThan(button.frame.midX, app.navigationBars.element(boundBy: app.navigationBars.count - 1).frame.midX, "top left", file: file, line: line)
        button.tap()
        taps += 1
        sleep(1)
    }
    private var backButton: XCUIElement {
        let named = app.navigationBars.buttons.matching(identifier: "BackButton")
        return named.count > 0 ? named.element(boundBy: named.count - 1) : app.navigationBars.element(boundBy: app.navigationBars.count - 1).buttons.element(boundBy: 0)
    }

    /// A kind of tie in the strip at the foot, which on an iPhone is longer than the screen.
    private func kind(_ which: String) -> XCUIElement {
        let chip = wait("castmap.kind.\(which)")
        for _ in 0..<5 where !app.frame.insetBy(dx: 8, dy: 0).contains(chip.frame) {
            let y = chip.frame.midY, left = chip.frame.minX < app.frame.minX + 8, w = app.frame.width
            at(CGPoint(x: w * (left ? 0.35 : 0.65), y: y)).press(forDuration: 0.05, thenDragTo: at(CGPoint(x: w * (left ? 0.65 : 0.35), y: y)), withVelocity: .default, thenHoldForDuration: 0.3)
            usleep(500_000)
        }
        return chip
    }

    private func drag(from: CGPoint, to: CGPoint) {
        let screen = app.coordinate(withNormalizedOffset: .zero)
        screen.withOffset(CGVector(dx: from.x, dy: from.y))
            .press(forDuration: 0.05, thenDragTo: screen.withOffset(CGVector(dx: to.x, dy: to.y)), withVelocity: XCUIGestureVelocity(rawValue: 900), thenHoldForDuration: 0)
    }

    // The whole map

    /// No band of empty page on any side, and nobody at the very edge.
    private func assertItFills(_ tag: String) {
        let picture = element("castmap.everyone").frame
        let all = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'castmap.name.'")).allElementsBoundByIndex.map(\.frame)
        let xs = all.map(\.midX), ys = all.map(\.midY)
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return XCTFail("nobody on it") }
        XCTAssertGreaterThan((right - left) / picture.width, 0.6, "\(tag): the map is as wide as there is room")
        XCTAssertGreaterThan((bottom - top) / picture.height, 0.7, "\(tag): and as tall")
        XCTAssertGreaterThan(left - picture.minX, 12, tag)
        XCTAssertGreaterThan(picture.maxX - right, 12, tag)
    }

    /// After a card on the page too, a sheet with a text to read is as wide as from the menu.
    private func assertToolSheet(_ what: String) {
        guard pad else { return }
        let width = app.navigationBars.element(boundBy: app.navigationBars.count - 1).frame.width
        XCTAssertGreaterThan(width, 700, "\(what) is only \(width) wide")
    }

    /// As large as a sheet gets, whatever it was opened from.
    private func assertItIsLarge(_ way: String) {
        guard pad else { return }
        let width = app.navigationBars.element(boundBy: app.navigationBars.count - 1).frame.width
        XCTAssertGreaterThan(width, app.frame.width * 0.8, "\(way): the map is only \(width) wide")
    }

    /// All of it at once: everybody, near, chosen, one kind of tie, the list, a search.
    private func everybody(_ people: Int, _ tag: String) {
        XCTAssertEqual(onTheMap, people, "everybody is on the map, and on the screen")
        XCTAssertFalse(element("castmap.tile.The Halloways").exists, "no groups in place of people")
        assertItIsLarge(tag)
        assertItFills(tag)
        snap("cast-\(tag)-fitted")
        let whole = name("Wren Halloway").frame

        choose("Wren Halloway")
        XCTAssertTrue(name("Wren Halloway").isSelected)
        snap("cast-\(tag)-chosen")
        wait("castmap.fit").tap()
        sleep(1)
        XCTAssertFalse(element("castmap.card").exists, "the whole map again, and nobody chosen")
        XCTAssertEqual(name("Wren Halloway").frame.midX, whole.midX, accuracy: 2)

        kind("family").tap()
        sleep(1)
        XCTAssertTrue(element("castmap.kind.family").isSelected)
        snap("cast-\(tag)-family")
        element("castmap.kind.family").tap()

        wait("castmap.everyone").pinch(withScale: 2.6, velocity: 2)
        sleep(1)
        XCTAssertTrue(element("castmap.everyone").exists)
        snap("cast-\(tag)-near")
        wait("castmap.fit").tap()
        sleep(1)
    }

    func testCastMapOfTwentyFive() {
        for (side, theme) in zip([UIDeviceOrientation.portrait, .landscapeLeft], ["sepia", "dark"]) where sides.contains(side) {
            openTheBook(["-cast", "25", "-readerTheme", theme])
            turn(side)
            openMapFromMenu()
            if theme == "sepia" { assertSepia(under: app.navigationBars["Cast Map"], "the map") }
            everybody(25, "25-\(called(side))")
            app.terminate()
        }
    }

    func testCastMapOfEighty() {
        for (side, theme) in zip([UIDeviceOrientation.portrait, .landscapeLeft], ["dark", "sepia"]) where sides.contains(side) {
            openTheBook(["-cast", "80", "-readerTheme", theme])
            turn(side)
            openMapFromPeople()
            // One of the first eighty is a place, and two are nothing to anybody yet.
            everybody(onTheMap, "80-\(called(side))")
            XCTAssertGreaterThan(onTheMap, 74)
            // Not every group's name has room on an iPhone.
            let near = [("The Halloways", "Corin Halloway"), ("The Vales", "Tilda Vale"), ("The Hales", "Joan Hale"), ("The Drays", "Roland Dray"), ("The Finches", "Silas Finch")]
                .first { element("castmap.group.\($0.0)").exists }
            guard let near else { return XCTFail("no group is named") }
            element("castmap.group.\(near.0)").tap()
            sleep(2)
            XCTAssertTrue(name(near.1).exists, "a group's name goes nearer to its people")
            XCTAssertLessThan(onTheMap, 75)
            snap("cast-80-\(called(side))-group")
            app.terminate()
        }
    }

    func testCastMapOfTwoHundred() {
        for (side, theme) in zip([UIDeviceOrientation.portrait, .landscapeLeft], ["sepia", "dark"]) where sides.contains(side) {
            openTheBook(["-cast", "200", "-readerTheme", theme])
            turn(side)
            openMapFromMenu()
            XCTAssertGreaterThan(onTheMap, 190)
            everybody(onTheMap, "200-\(called(side))")
            app.terminate()
        }
    }

    /// Opened again it is the same picture.
    func testCastMapIsTheSameEveryTime() {
        openTheBook(["-cast", "25"])
        openMapFromMenu()
        let people = ["Wren Halloway", "The clerk", "Lucian Ashdown", "Davit Moss"], before = people.map { name($0).frame }
        closeMap()
        openMapFromMenu()
        for (who, frame) in zip(people, before) {
            XCTAssertEqual(name(who).frame.midX, frame.midX, accuracy: 2, who)
            XCTAssertEqual(name(who).frame.midY, frame.midY, accuracy: 2, who)
        }
    }

    func testCastMapSmallDarkAndLargeText() {
        openTheBook(["-cast", "8", "-readerTheme", "dark"])
        openMapFromMenu()
        XCTAssertEqual(onTheMap, 8)
        snap("cast-30-eight-dark")
        app.terminate()
        openTheBook(["-cast", "25", "-readerTheme", "sepia", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        openMapFromMenu()
        XCTAssertEqual(onTheMap, 25)
        snap("cast-31-large-text")
        choose("Wren Halloway")
        snap("cast-32-large-text-chosen")
        wait("castmap.closeup").tap()
        XCTAssertTrue(wait("castmap.centre.Wren Halloway", 8).exists)
        sleep(1)
        snap("cast-33-large-text-close-up")
    }

    // Somebody chosen, with theirs

    /// Beside the card or over it: whoever is chosen and all of theirs, from the whole map, from nearer, and
    /// turned; without the card, the map is where it was.
    func testTheChosenAreSeenWithTheirs() {
        openTheBook(["-cast", "25", "-readerTheme", "sepia"])
        openMapFromMenu()
        func assertBack(_ few: [String], _ before: [CGPoint], _ named: String) {
            wait("castmap.card.close").tap()
            XCTAssertTrue(element("castmap.card").waitForNonExistence(timeout: 5))
            sleep(1)
            for (who, was) in zip(few, before) {
                XCTAssertTrue(name(who).exists, "\(named): \(who) is back")
                XCTAssertEqual(dot(who).x, was.x, accuracy: 2, "\(named): \(who)"); XCTAssertEqual(dot(who).y, was.y, accuracy: 2, "\(named): \(who)")
            }
        }
        let few = ["Wren Halloway", "The clerk"]
        for side in sides {
            turn(side)
            let whole = few.map(dot)
            choose("Wren Halloway")
            assertWrensPeopleAreClear("\(called(side)), from the whole map")
            snap("cast-50-\(called(side))-whole")
            // From her to somebody of hers it is still the same map to go back to.
            choose("The clerk")
            XCTAssertFalse(name("The clerk").frame.intersects(element("castmap.card").frame), "nor is he under his")
            assertBack(few, whole, "\(called(side)), the whole map")
            XCTAssertEqual(onTheMap, 25)
        }
        turn(.portrait)
        element("castmap.everyone").pinch(withScale: 1.5, velocity: 1)
        sleep(1)
        let near = dot("Wren Halloway"), there = onTheMap
        choose("Wren Halloway")
        assertWrensPeopleAreClear("from nearer")
        snap("cast-51-from-nearer")
        assertBack(["Wren Halloway"], [near], "from nearer")
        XCTAssertEqual(onTheMap, there, "at the same zoom")
        guard pad else { return }
        wait("castmap.fit").tap()
        sleep(1)
        choose("Wren Halloway")
        for side in [UIDeviceOrientation.landscapeLeft, .portrait] {
            turn(side)
            assertWrensPeopleAreClear("turned, \(called(side))")
        }
        wait("castmap.card.close").tap()
        sleep(1)
        XCTAssertEqual(onTheMap, 25, "and the whole map after it")
    }

    // What a finger means

    func testEveryTapMeansOneThing() {
        openTheBook(["-cast", "25", "-readerTheme", "sepia"])
        openMapFromMenu()
        choose("The clerk")
        // One of his, whom his card leaves clear.
        choose("Wren Halloway")
        XCTAssertFalse(name("The clerk").isSelected, "another tap, another person")
        // On nothing.
        let picture = element("castmap.everyone").frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: picture.minX + 5, dy: picture.minY + 5)).tap()
        XCTAssertTrue(element("castmap.card").waitForNonExistence(timeout: 5), "a tap on nothing: nobody is chosen")
        if !pad {
            choose("Wren Halloway")
            let card = element("castmap.card").frame
            drag(from: CGPoint(x: card.midX, y: card.minY + 14), to: CGPoint(x: card.midX, y: card.minY + 200))
            XCTAssertTrue(element("castmap.card").waitForNonExistence(timeout: 5), "swiped down: nobody is chosen")
            XCTAssertTrue(element("castmap.everyone").exists, "and the map stays")
        }
        // The line between two people, from near.
        wait("castmap.group.The Venns").tap()
        sleep(2)
        let a = dot("Odalys Venn"), b = dot("Teodor Venn")
        // It bends a little to one side.
        // Another line may cross it there: that one is put away and the next spot tried.
        let family = { self.element("castmap.tie").exists && self.element("castmap.tie").label.lowercased().contains("family") }
        for bow in [0.12, -0.12, 0.18, -0.18, 0.08, -0.08] where !family() {
            if element("castmap.tie").exists { wait("castmap.card.close").tap(); sleep(1) }
            at(CGPoint(x: (a.x + b.x) / 2 - (b.y - a.y) * bow, y: (a.y + b.y) / 2 + (b.x - a.x) * bow)).tap()
            sleep(1)
        }
        XCTAssertTrue(wait("castmap.tie").label.lowercased().contains("family"), "what is between the two")
        snap("cast-34-line")
        wait("castmap.tie.Teodor Venn").tap()
        sleep(1)
        XCTAssertTrue(name("Teodor Venn").isSelected)
        wait("castmap.card.close").tap()
        sleep(1)
        // Holding somebody: as in People.
        at(dot("Odalys Venn")).press(forDuration: 1.2)
        let mentions = menuItem(nil, "Find Every Mention")
        XCTAssertTrue(mentions.waitForExistence(timeout: 5), "holding somebody offers more")
        XCTAssertTrue(menuItem(nil, "Show Only Their People").exists)
        sleep(1)
        snap("cast-35-menu")
        mentions.tap()
        XCTAssertTrue(wait("find.mentions", 20).exists, "and the map makes way for it")
    }

    /// The drawn map keeps every drag for itself, and a drag down on a card over it puts the card away. A list
    /// is like in any other sheet: at its top a drag down closes it, further down it scrolls. And the bar
    /// always does.
    func testADragClosesTheMapFromAListNotFromTheMap() { dragsOnTheMap(.portrait) }

    /// By itself: both ways one after the other take longer than a test may.
    func testADragClosesTheMapFromAListOnItsSide() throws {
        try XCTSkipUnless(pad)
        dragsOnTheMap(.landscapeLeft)
    }

    private func dragsOnTheMap(_ side: UIDeviceOrientation) {
        openTheBook(["-cast", "25", "-readerTheme", "sepia"])
        func pull(_ frame: CGRect, by way: CGFloat? = nil) {
            let y = frame.minY + min(frame.height / 2, 60)
            drag(from: CGPoint(x: frame.midX, y: y), to: CGPoint(x: frame.midX, y: min(y + (way ?? (pad ? 900 : 400)), app.frame.maxY - 20)))
        }
        func assertClosed(_ what: String) {
            XCTAssertTrue(element("castmap.done").waitForNonExistence(timeout: 5), "a drag down on \(what) at its top closes the map")
            XCTAssertTrue(wait("book.web").exists, "to the page")
            sleep(1)
        }
        do {
            turn(side)
            openMapFromMenu()
            let picture = element("castmap.everyone").frame
            drag(from: CGPoint(x: picture.midX, y: picture.minY + 40), to: CGPoint(x: picture.midX, y: picture.maxY - 30))
            sleep(1)
            XCTAssertTrue(element("castmap.everyone").exists, "a drag down on the map leaves it open, \(called(side))")
            wait("castmap.fit").tap()
            sleep(1)
            if pad {
                choose("Wren Halloway")
                // At the side, or on 11 inch upright at the foot.
                let card = element("castmap.card").frame
                let from = CGPoint(x: card.midX, y: card.minY + min(card.height / 2, 60))
                // Slowly, and held before it is let go.
                at(from).press(forDuration: 0.05, thenDragTo: at(CGPoint(x: from.x, y: from.y + 40)), withVelocity: .slow, thenHoldForDuration: 0.5)
                sleep(1)
                XCTAssertTrue(element("castmap.card").exists, "a short drag leaves the card, \(called(side))")
                XCTAssertEqual(element("castmap.card").frame.minY, card.minY, accuracy: 2, "back where it was")
                pull(card)
                XCTAssertTrue(element("castmap.card").waitForNonExistence(timeout: 5), "a drag down puts the card away, \(called(side))")
                XCTAssertTrue(element("castmap.everyone").exists, "and the map stays")
                XCTAssertFalse(name("Wren Halloway").isSelected, "with nobody chosen")
                sleep(1)
            }

            // Further down it scrolls.
            wait("castmap.list.open").tap()
            let list = wait("castmap.list").frame
            sleep(1)
            drag(from: CGPoint(x: list.midX, y: list.minY + list.height * 0.7), to: CGPoint(x: list.midX, y: list.minY + list.height * 0.2))
            sleep(2)
            let tile = element("castmap.tile.The Halloways")
            XCTAssertTrue(!tile.exists || tile.frame.minY < list.minY, "the list is scrolled")
            pull(CGRect(x: list.minX, y: list.midY, width: list.width, height: 40), by: 90)
            sleep(1)
            XCTAssertTrue(element("castmap.list").exists, "further down a drag scrolls the list, \(called(side))")
            back()
            wait("castmap.list.open").tap()
            wait("castmap.tile.The Halloways")
            sleep(1)
            pull(element("castmap.tile.The Halloways").frame)
            assertClosed("the list, \(called(side)),")

            // Short and quick, as a hand does it. (`.fast` is only 750 points a second, and let go of that slowly
            // so near the top a sheet goes back up.)
            openMapFromMenu()
            wait("castmap.list.open").tap()
            let quick = wait("castmap.tile.The Halloways").frame
            sleep(1)
            at(CGPoint(x: quick.midX, y: quick.midY)).press(forDuration: 0.02, thenDragTo: at(CGPoint(x: quick.midX, y: quick.midY + 350)), withVelocity: XCUIGestureVelocity(rawValue: 3000), thenHoldForDuration: 0)
            assertClosed("the list, quickly, \(called(side)),")

            openMapFromMenu()
            wait("castmap.list.open").tap()
            wait("castmap.tile.The Halloways").tap()
            let row = wait("castmap.row.Corin Halloway")
            sleep(1)
            pull(row.frame)
            assertClosed("a group, \(called(side)),")

            openMapFromMenu()
            let bar = app.navigationBars["Cast Map"].frame
            drag(from: CGPoint(x: bar.minX + bar.width * 0.3, y: bar.midY), to: CGPoint(x: bar.minX + bar.width * 0.3, y: app.frame.height * 0.95))
            assertClosed("the bar, \(called(side)),")
        }
    }

    // Walks through it, with what they cost

    /// (a) Who is this on my page, who is their brother, and back to reading.
    func testWalkFromAPersonToTheirBrother() {
        openTheCard(of: "Wren", ["-readerTheme", "sepia"])
        taps = 1 // Holding the name.
        snap("walk-a-1-card")
        tap(wait("person.map"))
        XCTAssertTrue(wait("castmap.centre.Wren Halloway", 20).exists, "it opens on them")
        sleep(1)
        assertItIsLarge("from a card on the page")
        sleep(1)
        snap("walk-a-2-their-people")
        tap(wait("castmap.person.Corin Halloway"))
        XCTAssertTrue(wait("person.tie.Wren Halloway").label.contains("brother and sister"), "who he is, and what to her")
        XCTAssertTrue(element("castmap.centre.Wren Halloway").exists, "nothing else moved")
        snap("walk-a-3-brother")
        back()
        XCTAssertTrue(wait("castmap.everyone").exists, "Back is the whole map")
        XCTAssertTrue(wait("castmap.name.Wren Halloway").isSelected, "with her still chosen")
        sleep(2)
        XCTAssertFalse(element("castmap.card").frame.contains(CGPoint(x: name("Wren Halloway").frame.midX, y: name("Wren Halloway").frame.midY)), "and not under her card")
        snap("walk-a-4-whole-map")
        tap(wait("castmap.done"))
        XCTAssertTrue(wait("book.web").exists)
        XCTAssertFalse(element("person.card").exists, "and the page is as it was")
        snap("walk-a-5-reading")
        // Without the look at the whole map, one less.
        XCTAssertEqual(taps, 5, "hold, See on Map, the brother, Back, Done")
    }

    /// (b) Look at everybody, go near, choose, only their people, two people on, back to the same place.
    func testWalkTwoPeopleOnAndBack() {
        openTheBook(["-cast", "80", "-readerTheme", "dark"])
        taps = 0
        showBookControls()
        tap(wait("book.more"))
        tap(menuItem("book.castMap", "Cast Map"))
        waitForTheMap()
        snap("walk-b-1-everybody")
        element("castmap.everyone").pinch(withScale: 2.2, velocity: 2)
        sleep(1)
        snap("walk-b-2-near")
        choose("Wren Halloway")
        let before = name("Wren Halloway").frame, there = onTheMap
        snap("walk-b-3-chosen")
        tap(wait("castmap.closeup"))
        wait("castmap.centre.Wren Halloway")
        snap("walk-b-4-close-up")
        var way = ["Wren Halloway"]
        for step in 5...6 {
            let next = first("castmap.person.").label
            tap(first("castmap.person."))
            tap(wait("castmap.closeup"))
            XCTAssertTrue(wait("castmap.centre.\(next)").exists, "\(next) in the middle, on a page of their own")
            way.append(next)
            snap("walk-b-\(step)-on")
        }
        back()
        XCTAssertTrue(wait("castmap.centre.\(way[1])").exists)
        back()
        XCTAssertTrue(wait("castmap.centre.\(way[0])").exists)
        back()
        wait("castmap.everyone")
        sleep(1)
        XCTAssertEqual(name("Wren Halloway").frame.midX, before.midX, accuracy: 2, "the same place")
        XCTAssertEqual(name("Wren Halloway").frame.midY, before.midY, accuracy: 2)
        XCTAssertEqual(onTheMap, there, "at the same zoom")
        XCTAssertTrue(name("Wren Halloway").isSelected, "with the same one chosen")
        snap("walk-b-7-back")
        XCTAssertEqual(taps, 11, "menu, Cast Map, choose, only their people, twice two, three times Back")
        // Holding Back shows the way here.
        tap(wait("castmap.closeup"))
        tap(first("castmap.person."))
        tap(wait("castmap.closeup"))
        backButton.press(forDuration: 1.2)
        sleep(1)
        snap("walk-b-8-the-way-here")
        let home = app.buttons.matching(NSPredicate(format: "label == 'Cast Map'")).allElementsBoundByIndex.last
        home?.tap()
        XCTAssertTrue(wait("castmap.everyone").exists, "and leads home at once")
    }

    /// (c) Search somebody, then look around; and everybody as a list.
    func testWalkSearchThenLookAround() {
        openTheBook(["-cast", "80", "-readerTheme", "sepia"])
        openMapFromPeople()
        let whole = onTheMap
        let field = wait("castmap.search"), place = field.frame
        field.tap()
        field.typeText("hob")
        XCTAssertTrue(wait("castmap.row.The clerk").exists, "found by another name")
        snap("walk-c-1-search")
        element("castmap.row.The clerk").tap()
        sleep(2)
        XCTAssertTrue(wait("castmap.name.The clerk").isSelected, "found, and the map goes there")
        XCTAssertTrue(app.frame.contains(name("The clerk").frame))
        XCTAssertEqual(field.frame.midY, place.midY, accuracy: 4, "the search is where it was")
        snap("walk-c-2-found")
        let picture = element("castmap.everyone").frame, before = name("The clerk").frame
        XCTAssertGreaterThan(before.width, 0)
        XCTAssertTrue(picture.insetBy(dx: 40, dy: 40).contains(CGPoint(x: before.midX, y: before.midY)), "well inside it")
        XCTAssertFalse(element("castmap.card").frame.contains(CGPoint(x: before.midX, y: before.midY)), "clear of the card")
        XCTAssertLessThan(onTheMap, whole, "and nearer than with everybody on the screen")
        // Slowly and held at the end, on the map's own part: thrown, it would go on by itself.
        let from = CGPoint(x: picture.minX + picture.width * 0.2, y: picture.minY + picture.height * 0.15)
        let screen = app.coordinate(withNormalizedOffset: .zero)
        screen.withOffset(CGVector(dx: from.x, dy: from.y))
            .press(forDuration: 0.05, thenDragTo: screen.withOffset(CGVector(dx: from.x + 60, dy: from.y + 60)), withVelocity: .slow, thenHoldForDuration: 0.4)
        sleep(2)
        XCTAssertTrue(element("castmap.everyone").exists, "a drag down moves the map, not the sheet")
        let after = wait("castmap.name.The clerk").frame
        XCTAssertGreaterThan(hypot(after.midX - before.midX, after.midY - before.midY), 25, "moved from \(before) to \(after)")
        snap("walk-c-3-around")
        kind("enemy").tap()
        wait("castmap.list.open").tap()
        sleep(1)
        XCTAssertFalse(element("castmap.row.Pim Aldergate").exists, "the list keeps the filter")
        snap("walk-c-4-list-enemies")
        kind("enemy").tap()
        XCTAssertTrue(wait("castmap.tile.The Halloways").exists)
        sleep(1)
        snap("walk-c-5-list")
        element("castmap.tile.The Halloways").tap()
        XCTAssertTrue(wait("castmap.row.Corin Halloway").exists)
        sleep(1)
        snap("walk-c-6-group")
        element("castmap.row.Corin Halloway").tap()
        XCTAssertTrue(wait("castmap.centre.Corin Halloway").exists)
        back()
        XCTAssertTrue(wait("castmap.row.Corin Halloway").exists, "back in the group")
        wait("castmap.group.show").tap()
        sleep(2)
        XCTAssertTrue(wait("castmap.name.Corin Halloway").exists, "and from there to its place on the map")
        snap("walk-c-7-group-on-the-map")
    }

    /// (d) and (e) The iPad on its side and turned; and the app left and come back to.
    func testWalkTurnedAndLeft() {
        openTheBook(["-cast", "25", "-readerTheme", "dark"])
        openMapFromMenu()
        choose("Wren Halloway")
        let before = onTheMap
        if pad {
            turn(.landscapeLeft)
            XCTAssertTrue(name("Wren Halloway").isSelected, "turned, she is still chosen")
            XCTAssertGreaterThan(element("castmap.card").frame.midX, app.frame.midX, "her card at the side")
            assertWrensPeopleAreClear("turned with her card open")
            snap("walk-d-1-on-its-side")
            wait("castmap.closeup").tap()
            wait("castmap.centre.Wren Halloway")
            sleep(1)
            snap("walk-d-2-close-up")
            first("castmap.person.").tap()
            sleep(1)
            snap("walk-d-3-somebody-of-hers")
            back()
            wait("castmap.fit").tap()
            sleep(1)
            snap("walk-d-4-everybody")
            turn(.portrait)
            XCTAssertEqual(onTheMap, 25, "the whole map stays whole")
            snap("walk-e-1-turned-back")
            choose("Wren Halloway")
        }
        wait("castmap.closeup").tap()
        wait("castmap.centre.Wren Halloway")
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        // The system looks at the app both ways up as it goes: let it come to rest.
        sleep(2)
        wait("castmap.centre.Wren Halloway", 10)
        snap("walk-e-2-left-and-back")
        back()
        XCTAssertTrue(wait("castmap.name.Wren Halloway").isSelected)
        XCTAssertGreaterThanOrEqual(onTheMap, before - 1)
    }

    // The sheet

    /// Dragged down by its bar it closes, whichever page of it is on top; the map itself never closes it.
    func testCastMapClosesWithADrag() {
        executionTimeAllowance = 600
        openTheBook(["-cast", "25", "-readerTheme", "sepia"])
        for side in sides {
            turn(side)
            for step in ["the map", "close-up", "card", "list"] {
                openMapFromMenu()
                let picture = element("castmap.everyone").frame
                drag(from: CGPoint(x: picture.midX, y: picture.minY + 30), to: CGPoint(x: picture.midX, y: picture.maxY - 20))
                sleep(1)
                XCTAssertTrue(element("castmap.everyone").exists, "\(step), \(called(side)): moving the map leaves it open")
                switch step {
                case "close-up", "card":
                    wait("castmap.fit").tap()
                    sleep(1)
                    choose("Wren Halloway")
                    wait("castmap.closeup").tap()
                    wait("castmap.centre.Wren Halloway")
                    sleep(1)
                    let area = element("castmap.map").frame
                    drag(from: CGPoint(x: area.minX + 12, y: area.minY + 20), to: CGPoint(x: area.minX + 12, y: area.maxY - 10))
                    sleep(1)
                    XCTAssertTrue(element("castmap.centre.Wren Halloway").exists, "nor does a drag on the close-up")
                    if step == "card", element("castmap.card.more").exists {
                        element("castmap.card.more").tap()
                        wait("castmap.fullcard")
                        sleep(1)
                    }
                case "list":
                    wait("castmap.list.open").tap()
                    wait("castmap.list")
                    sleep(1)
                default: break
                }
                let bar = app.navigationBars.element(boundBy: app.navigationBars.count - 1).frame
                drag(from: CGPoint(x: bar.minX + bar.width * 0.3, y: bar.midY), to: CGPoint(x: bar.minX + bar.width * 0.3, y: app.frame.height * 0.97))
                XCTAssertTrue(element("castmap.done").waitForNonExistence(timeout: 5), "\(step), \(called(side)): a drag on its bar closes it")
                XCTAssertTrue(wait("book.web").exists, "to the page")
                sleep(1)
            }
            guard pad else { continue }
            openMapFromMenu()
            XCTAssertGreaterThan(app.navigationBars["Cast Map"].frame.width, app.frame.width * 0.8, "as large as a sheet gets")
            tapAt(0.012, 0.5)
            XCTAssertTrue(element("castmap.done").waitForNonExistence(timeout: 5), "a tap beside it, \(called(side))")
            sleep(1)
        }
    }

    func testCastMapFromPeoplesPages() {
        openTheBook(["-castDemo"])
        pick("book.who", "People")
        wait("who.list", 10)
        scrollTo("who.item.The clerk").tap()
        wait("person.map", 10).tap()
        XCTAssertTrue(wait("castmap.centre.The clerk", 20).exists, "from their page in People, over it")
        sleep(1)
        assertItIsLarge("from People")
        wait("castmap.done").tap()
        XCTAssertTrue(wait("person.card", 8).exists, "back on their page")
    }

    /// The card over the names: there at once, not while searching, and the same row's place after.
    func testTheMapStandsOverPeople() {
        openTheBook(["-castDemo", "-readerTheme", "sepia"])
        for side in sides {
            turn(side)
            pick("book.who", "People")
            let card = wait("people.map", 12)
            XCTAssertEqual(card.label, "Cast Map", "it says what it is")
            let row = first("who.item.").frame
            sleep(2)
            XCTAssertEqual(first("who.item.").frame.minY, row.minY, accuracy: 2, "nothing moves as it is drawn")
            XCTAssertLessThan(card.frame.minY, row.minY, "over the names")
            snap("cast-01-in-people-\(called(side))")
            let search = app.searchFields.firstMatch
            search.tap()
            search.typeText("hob")
            XCTAssertTrue(wait("who.item.The clerk").exists)
            XCTAssertFalse(element("people.map").exists, "not while searching")
            let clear = search.buttons.firstMatch
            if clear.exists { clear.tap() }
            let cancel = app.buttons.matching(NSPredicate(format: "label IN {'Cancel', 'Close', 'close'}")).firstMatch
            if cancel.exists { cancel.tap(); sleep(1) }
            if !element("who.list").exists { continue }
            element("who.item.Wren Halloway").press(forDuration: 1.2)
            XCTAssertTrue(menuItem(nil, "See on Map").waitForExistence(timeout: 5), "holding a row offers what holding somebody on the map does")
            sleep(1)
            snap("cast-02-held-in-people-\(called(side))")
            menuItem(nil, "See on Map").tap()
            XCTAssertTrue(wait("castmap.centre.Wren Halloway", 15).exists)
            closeMap()
        }
    }

    /// The map covers the reader: the book's other tools must still answer afterwards.
    func testAskingAfterTheCastMap() {
        openTheBook(["-cast", "25"])
        openMapFromPeople()
        closeMap()
        pick("book.ask", "Ask")
        let field = wait("ask.field")
        field.tap()
        field.typeText("Who keeps the map?")
        wait("ask.send").tap()
        XCTAssertTrue(wait("ask.pending").exists, "the question is sent")
        XCTAssertTrue(wait("ask.item.2", 40).buttons.matching(identifier: "ask.cite.1").firstMatch.waitForExistence(timeout: 40),
                      "and its answer still arrives")
        wait("ask.done").tap()
    }

    /// From the card on the map to the book, with the way back to the page.
    func testFromTheMapToThePage() {
        openTheBook(["-cast", "25"])
        openMapFromMenu()
        choose("Wren Halloway")
        wait("person.last", 15).tap()
        XCTAssertTrue(wait("ask.back", 25).exists, "the page opens, with the way back")
        XCTAssertFalse(element("castmap.done").exists)
        snap("cast-36-page")
    }

    /// A look at a page from the map, and the way back: the map as it was left, to the point. Reading on
    /// from there instead forgets it.
    func testBackToTheMapAsItWas() {
        openTheBook(["-cast", "25"])
        openMapFromMenu()
        let field = wait("castmap.search")
        field.tap()
        field.typeText("wren")
        wait("castmap.row.Wren Halloway").tap()
        sleep(2)
        XCTAssertTrue(wait("castmap.name.Wren Halloway").isSelected)
        let picture = element("castmap.everyone").frame
        drag(from: CGPoint(x: picture.midX, y: picture.minY + 150), to: CGPoint(x: picture.midX + 40, y: picture.minY + 210))
        sleep(2)
        let left = name("Wren Halloway").frame
        snap("cast-37-left")
        wait("person.last", 15).tap()
        wait("ask.back", 25).tap()
        XCTAssertTrue(wait("castmap.everyone", 20).exists, "back on the page, and the map with it")
        XCTAssertTrue(name("Wren Halloway").waitForExistence(timeout: 10))
        sleep(1)
        snap("cast-38-as-it-was")
        XCTAssertTrue(name("Wren Halloway").isSelected, "she is still chosen")
        let now = name("Wren Halloway").frame
        XCTAssertEqual(now.midX, left.midX, accuracy: 1.5, "where she was")
        XCTAssertEqual(now.midY, left.midY, accuracy: 1.5, "where she was")
        XCTAssertEqual(now.width, left.width, accuracy: 1.5, "and as near")

        wait("person.last", 15).tap()
        wait("ask.stay", 25).tap()
        sleep(3)
        XCTAssertFalse(element("castmap.everyone").exists, "reading on from here, no map comes")
        if !element("book.more").exists { showBookControls() }
        openMapFromMenu()
        XCTAssertFalse(element("castmap.card").exists, "and the next one starts afresh")
        wait("castmap.done").tap()
    }

    /// From the book's page too, by name. Started over, that forgets everyone the reader hasn't met
    /// again; and there is no way to the map with it switched off.
    func testCastMapOnTheBooksPage() {
        launch(["-castDemo"])
        openBookPage()
        scrollStripTo("bookdetail.castMap").tap()
        waitForTheMap()
        snap("cast-40-from-book-page")
        closeMap()
        wait("bookdetail.more").tap()
        XCTAssertTrue(menuItem("book.castMap", "Cast Map").waitForExistence(timeout: 4), "and in its menu")
        sleep(1)
        snap("cast-41-book-page-menu")
        menuItem(nil, "Start From Beginning").tap()
        let sure = app.buttons["Start Over"].firstMatch
        XCTAssertTrue(sure.waitForExistence(timeout: 4))
        sure.tap()
        XCTAssertTrue(element("bookdetail.who").waitForNonExistence(timeout: 10), "People goes with the old place")
        XCTAssertFalse(element("bookdetail.castMap").exists, "and the map")
        app.terminate()
        launch(["-castDemo", "-aiOff", "connections"])
        openBookPage()
        wait("bookdetail.who").tap()
        wait("who.item.Wren Halloway", 15)
        sleep(2)
        XCTAssertFalse(element("people.map").exists, "it goes with its switch")
        wait("who.done").tap()
        XCTAssertFalse(element("bookdetail.castMap").exists)
    }

    /// The strip runs sideways where it is wider than the screen.
    private func scrollStripTo(_ id: String) -> XCUIElement {
        let entry = wait(id, 15), ask = element("bookdetail.who")
        // Off the screen it can't even be asked whether it can be tapped.
        for _ in 0..<4 where !app.frame.contains(entry.frame) {
            let row = ask.exists ? ask.frame : entry.frame, y = row.midY, screen = app.coordinate(withNormalizedOffset: .zero)
            screen.withOffset(CGVector(dx: app.frame.width * 0.8, dy: y))
                .press(forDuration: 0.05, thenDragTo: screen.withOffset(CGVector(dx: app.frame.width * 0.3, dy: y)), withVelocity: .default, thenHoldForDuration: 0.3)
            sleep(1)
        }
        return entry
    }

    // MARK: The menus

    /// The same few entries on the page and in the reader, all of them open, and no scrolling on iPhone.
    func testTheMenusAreShort() {
        launch(["-castDemo"])
        openBookPage()
        sleep(1)
        snap("menu-01-book-page")
        func check(_ place: String) {
            for (id, title) in [("book.catchUp", "Catch Up"), ("book.who", "People"), ("book.castMap", "Cast Map"), ("book.ask", "Ask"), ("book.theories", "My Theories")] {
                let entry = menuItem(id, title)
                XCTAssertTrue(entry.waitForExistence(timeout: 4), "\(title) in \(place)")
                XCTAssertTrue(entry.isEnabled, "\(title) opens")
            }
            for gone in ["Previously On", "I'm Lost", "Who's Who", "Story So Far", "Ask the Book", "Talk About the Book"] {
                XCTAssertFalse(menuItem(nil, gone).exists, "\(gone) is part of another in \(place)")
            }
        }
        wait("bookdetail.more").tap()
        check("the page's menu")
        sleep(1)
        snap("menu-02-book-page-open")
        closeMenu()
        sleep(1)
        openReader()
        showBookControls()
        sleep(1)
        snap("menu-03-reader-bar")
        wait("book.more").tap()
        check("the reader's menu")
        let last = menuItem("book.finish", "Mark as Finished")
        XCTAssertTrue(last.exists && last.isHittable, "the whole menu fits the screen")
        sleep(1)
        snap("menu-04-reader-open")
    }
}
