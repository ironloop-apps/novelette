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
        snap("people-04-asked")
        wait("ask.done").tap()
    }

    func testEveryMention() {
        openTheCard(of: "Wren")
        wait("person.mentions").tap()
        XCTAssertTrue(wait("find.mentions", 15).label.contains("the latest first"))
        XCTAssertTrue(wait("find.result.0").label.contains("Wren"))
        sleep(1)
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
        wait("who.item.The clerk", 10).tap()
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
        wait("brief.part.0", 25)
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

    /// Who is on this page first, then in this chapter; places on their own side; the map one tap away.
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
        scrollTo("who.item.Wren Halloway", up: true)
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
        XCTAssertTrue(first("castmap.centre.").waitForExistence(timeout: 20), "the map, on whoever this page is about")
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
        XCTAssertTrue(wait("catchup.chapter.0").label.contains("still smoking"), "each chapter with its line")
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
        XCTAssertTrue(wait("brief.part.0", 6).exists, "the scene of this page isn't asked for again")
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
        XCTAssertTrue(wait("catchup.chapters.waiting", 8).exists, "it opens, and says why there is no recap")
        sleep(1)
        snap("catch-20-nothing-yet")
        app.terminate()
        launch(["-aiState", "offline"])
        openBookPage()
        openReader()
        openCatchUp()
        XCTAssertTrue(wait("brief.retry", 12).exists, "with a way to try again")
        XCTAssertTrue(wait("ai.retry").exists)
        snap("catch-21-offline")
    }

    // MARK: The Cast Map

    private func openMap(_ more: [String] = []) {
        launch(["-cast", "25"] + more)
        openBookPage()
        openReader()
        openMapFromPeople()
    }

    /// One tap from the People list, over it.
    private func openMapFromPeople() {
        pick("book.who", "People")
        wait("people.map", 12).tap()
        XCTAssertTrue(first("castmap.centre.").waitForExistence(timeout: 25), "somebody is in the middle")
        sleep(1)
    }

    /// Back through the list to the page.
    private func closeMap() {
        wait("castmap.done").tap()
        XCTAssertTrue(element("castmap.done").waitForNonExistence(timeout: 5))
        wait("who.done", 6).tap()
        XCTAssertTrue(element("who.list").waitForNonExistence(timeout: 5))
    }

    private var around: Int {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'castmap.person.'")).count
    }

    private func tapName(_ name: String) {
        wait("castmap.person.\(name)").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(wait("castmap.centre.\(name)").exists, "\(name) comes to the middle")
        sleep(1)
    }

    private func showEveryone() {
        let side = app.segmentedControls.buttons["Everyone"].firstMatch
        XCTAssertTrue(side.waitForExistence(timeout: 5), "the map has its second side")
        side.tap()
    }

    /// One person, the people around them, a tap to go on and the way back.
    func testCastMapOnePerson() {
        openMap()
        let start = first("castmap.centre.").label
        XCTAssertGreaterThan(around, 3, "with the people around")
        XCTAssertFalse(element("castmap.person.The cold city").exists, "places stay off the map")
        XCTAssertFalse(first("castmap.kind.").exists, "the words are on the lines, so there is no legend")
        XCTAssertTrue(element("castmap.card").exists || pad, "and a card about them")
        snap("cast-01-one-person")
        for i in 0..<app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'castmap.person.'")).count {
            let name = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'castmap.person.'")).element(boundBy: i)
            XCTAssertTrue(app.frame.contains(name.frame), "\(name.label) is on the screen")
        }

        if start != "Wren Halloway" { tapName("Wren Halloway") }
        if element("castmap.more").exists {
            wait("castmap.more").tap()
            XCTAssertTrue(first("castmap.rest.").waitForExistence(timeout: 5), "who had no room is a tap away")
            sleep(1)
            snap("cast-02-more")
            wait("castmap.rest.done").tap()
            sleep(1)
        }
        tapName("The harbour master")
        snap("cast-03-moved")
        wait("castmap.step.Wren Halloway").tap()
        XCTAssertTrue(wait("castmap.centre.Wren Halloway").exists, "the trail leads back")
        XCTAssertFalse(element("castmap.step.The harbour master").exists)
        sleep(1)

        // The middle opens the whole card, and its last place the page.
        wait("castmap.centre.Wren Halloway").tap()
        if element("castmap.card.close").waitForExistence(timeout: 3) {
            sleep(1)
            snap("cast-04-card")
            element("castmap.card.close").tap()
            sleep(1)
        }
        wait("person.last", 15).tap()
        XCTAssertTrue(wait("ask.back", 25).exists, "the page opens, with the way back")
        XCTAssertFalse(element("castmap.done").exists)
        snap("cast-05-page")
    }

    /// Holding a name; and what is between two people, from their line.
    func testCastMapLinesAndMenu() {
        openMap()
        if !element("castmap.centre.Wren Halloway").exists { tapName("Wren Halloway") }
        let clerk = wait("castmap.person.The clerk").frame, middle = element("castmap.centre.Wren Halloway").frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: (clerk.midX + middle.midX) / 2, dy: (clerk.midY + middle.midY) / 2)).tap()
        XCTAssertTrue(wait("person.tie.The clerk", 5).exists, "a tap on the line says what is between them")
        sleep(1)
        snap("cast-06-line")
        element("castmap.person.The clerk").press(forDuration: 1.2)
        let mentions = menuItem(nil, "Find Every Mention")
        XCTAssertTrue(mentions.waitForExistence(timeout: 5), "holding a name offers more")
        sleep(1)
        snap("cast-07-menu")
        mentions.tap()
        XCTAssertTrue(wait("find.mentions", 20).exists, "and the map makes way for it")
    }

    func testCastMapFromACard() {
        openTheCard(of: "Wren")
        wait("person.map").tap()
        XCTAssertTrue(wait("castmap.centre.Wren Halloway", 20).exists, "the map opens on them")
        wait("castmap.done").tap()
        XCTAssertTrue(element("castmap.done").waitForNonExistence(timeout: 5))
        XCTAssertTrue(wait("book.web").exists, "back on the page")
        // And from their page in People, over it.
        pick("book.who", "People")
        wait("who.item.The clerk", 10).tap()
        wait("person.map", 10).tap()
        XCTAssertTrue(wait("castmap.centre.The clerk", 20).exists)
        wait("castmap.done").tap()
        XCTAssertTrue(wait("person.card", 8).exists, "back on their page")
    }

    /// Everybody: one picture for a middling cast, with search and the list.
    func testCastMapEveryone() {
        openMap()
        showEveryone()
        XCTAssertTrue(first("castmap.name.").waitForExistence(timeout: 20))
        sleep(1)
        snap("cast-10-everyone")
        wait("castmap.fit").tap()
        sleep(1)
        snap("cast-11-everyone-fitted")
        wait("castmap.name.Wren Halloway").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(wait("castmap.card.more").exists, "a tap says who it is")
        sleep(1)
        snap("cast-12-everyone-card")
        wait("castmap.card.close").tap()
        wait("castmap.kind.family").tap()
        sleep(1)
        XCTAssertTrue(element("castmap.kind.family").isSelected)
        snap("cast-13-family")
        wait("castmap.mode").tap()
        XCTAssertTrue(wait("castmap.row.Wren Halloway").exists, "the same in words")
        XCTAssertFalse(element("castmap.row.Pim Aldergate").exists, "with the same filter")
        wait("castmap.kind.family").tap()
        sleep(1)
        snap("cast-14-list")
        let field = wait("castmap.search")
        field.tap()
        field.typeText("hob")
        XCTAssertTrue(wait("castmap.row.The clerk").exists, "found by another name")
        snap("cast-15-search")
        element("castmap.row.The clerk").tap()
        XCTAssertTrue(wait("castmap.centre.The clerk", 8).exists, "a name found goes to the middle")
    }

    /// Eighty people: groups with their number instead of a tangle.
    func testCastMapOfEighty() {
        launch(["-cast", "80", "-readerTheme", "sepia"])
        openBookPage()
        openReader()
        openMapFromPeople()
        assertSepia(under: app.navigationBars[first("castmap.centre.").label], "the map")
        snap("cast-20-eighty-one-person")
        showEveryone()
        XCTAssertTrue(wait("castmap.group.The Halloways", 10).exists, "families have their name")
        XCTAssertFalse(element("castmap.more").exists)
        sleep(1)
        snap("cast-21-eighty-groups")
        element("castmap.group.The Halloways").tap()
        XCTAssertTrue(wait("castmap.name.Corin Halloway", 15).exists, "and open into their people")
        sleep(1)
        snap("cast-22-eighty-one-group")
        wait("castmap.groups.back").tap()
        wait("castmap.mode").tap()
        XCTAssertTrue(first("castmap.row.").waitForExistence(timeout: 5))
        sleep(1)
        snap("cast-23-eighty-list")
        let field = wait("castmap.search")
        field.tap()
        field.typeText("Locke")
        XCTAssertTrue(first("castmap.row.").waitForExistence(timeout: 5))
        first("castmap.row.").tap()
        XCTAssertTrue(first("castmap.centre.").waitForExistence(timeout: 8))
        sleep(1)
        snap("cast-24-eighty-found")
    }

    /// Eight people, in the dark; and with large text, where fewer stand around.
    func testCastMapSmallDarkAndLargeText() {
        launch(["-cast", "8", "-readerTheme", "dark"])
        openBookPage()
        openReader()
        openMapFromPeople()
        snap("cast-30-eight-dark")
        showEveryone()
        XCTAssertTrue(first("castmap.name.").waitForExistence(timeout: 15))
        sleep(1)
        snap("cast-31-eight-everyone-dark")
        app.terminate()
        openMap(["-readerTheme", "sepia", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        snap("cast-32-large-text-sepia")
        XCTAssertGreaterThan(around, 0)
        showEveryone()
        sleep(3)
        snap("cast-33-large-text-everyone")
    }

    /// The map covers the whole reader: the book's other tools must still answer afterwards.
    func testAskingAfterTheCastMap() {
        openMap()
        closeMap()
        pick("book.ask", "Ask the Book")
        let field = wait("ask.field")
        field.tap()
        field.typeText("Who keeps the map?\n")
        XCTAssertTrue(wait("ask.pending").exists, "the question is sent")
        XCTAssertTrue(wait("ask.item.1", 40).buttons.matching(identifier: "ask.cite.1").firstMatch.waitForExistence(timeout: 40),
                      "and its answer still arrives")
        wait("ask.done").tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        pick("book.talk", "Talk About the Book")
        let say = wait("talk.field")
        say.tap()
        say.typeText("And who drew it?")
        wait("talk.send").tap()
        XCTAssertTrue(wait("talk.pending", 8).exists, "Talk About the Book still sends")
    }

    /// From the book's page too. Started over, that forgets everyone the reader hasn't met again;
    /// and there is no way to the map with it switched off.
    func testCastMapGoesWhenNotWanted() {
        launch(["-castDemo"])
        openBookPage()
        wait("bookdetail.who").tap()
        wait("people.map", 15).tap()
        XCTAssertTrue(first("castmap.centre.").waitForExistence(timeout: 20), "from the book's page too")
        sleep(1)
        snap("cast-40-from-book-page")
        closeMap()
        wait("bookdetail.more").tap()
        menuItem(nil, "Start From Beginning").tap()
        let sure = app.buttons["Start Over"].firstMatch
        XCTAssertTrue(sure.waitForExistence(timeout: 4))
        sure.tap()
        XCTAssertTrue(element("bookdetail.who").waitForNonExistence(timeout: 10), "People goes with the old place")
        app.terminate()
        launch(["-castDemo", "-aiOff", "connections"])
        openBookPage()
        wait("bookdetail.who").tap()
        wait("who.item.Wren Halloway", 15)
        sleep(2)
        XCTAssertFalse(element("people.map").exists, "it goes with its switch")
    }

    // MARK: The menus

    /// The same few entries on the page and in the reader, all of them open, and no scrolling on iPhone.
    func testTheMenusAreShort() {
        launch(["-castDemo"])
        openBookPage()
        sleep(1)
        snap("menu-01-book-page")
        func check(_ place: String) {
            for (id, title) in [("book.catchUp", "Catch Up"), ("book.who", "People"), ("book.ask", "Ask the Book"), ("book.theories", "My Theories")] {
                let entry = menuItem(id, title)
                XCTAssertTrue(entry.waitForExistence(timeout: 4), "\(title) in \(place)")
                XCTAssertTrue(entry.isEnabled, "\(title) opens")
            }
            for gone in ["Previously On", "I'm Lost", "Who's Who", "Cast Map", "Story So Far"] {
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
