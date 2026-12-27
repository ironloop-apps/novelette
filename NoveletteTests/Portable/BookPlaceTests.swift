import XCTest
@testable import Novelette

final class BookPlaceTests: XCTestCase {
    private func place(_ resource: String = "res-1", _ progression: Double = 0.3, total: Double? = 0.42, at: String? = nil) -> PublicationLocator {
        PublicationLocator(revisionId: "r1", resourceId: resource, progression: progression, totalProgression: total, updatedAt: at)
    }

    // MARK: Visits

    func testAVisitEndsOnceTheReaderReadsUpToTheirPage() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        XCTAssertFalse(visit.reached(0.42), "a late report from the page being left")
        XCTAssertFalse(visit.reached(0.1), "landed")
        visit.turned()
        XCTAssertFalse(visit.reached(0.2))
        XCTAssertFalse(visit.reached(0.41))
        XCTAssertTrue(visit.reached(0.42), "back at the page they left")
    }

    func testJumpingPastHomeIsNotReadingUpToIt() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        XCTAssertFalse(visit.reached(0.1))
        visit.turned()
        XCTAssertFalse(visit.reached(0.12))
        visit.jumped()
        XCTAssertFalse(visit.reached(0.9), "a second jump, beyond home")
        visit.turned()
        XCTAssertFalse(visit.reached(0.95), "reading on from there is still elsewhere")
        XCTAssertTrue(visit.reached(0.4), "reading back over home ends it")
    }

    func testAJumpWithinTheSamePageEndsAtTheNextTurn() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        XCTAssertFalse(visit.reached(0.421, samePage: true))
        visit.turned()
        XCTAssertTrue(visit.reached(0.44))
    }

    func testANoteBeyondHomeDoesNotEndTheVisit() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        XCTAssertFalse(visit.reached(0.1), "a search result early in the book")
        visit.followedLink()
        XCTAssertFalse(visit.reached(0.95), "its note at the end of the book")
        visit.turned()
        XCTAssertFalse(visit.reached(0.96), "reading the notes")
        visit.followedLink()
        XCTAssertFalse(visit.reached(0.1), "back to the search result")
    }

    func testANotesLinkBackEndsTheVisit() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        XCTAssertFalse(visit.reached(0.95), "the note")
        var scrolled = visit
        visit.followedLink()
        XCTAssertTrue(visit.reached(0.42, samePage: true), "back on the page left")
        scrolled.followedLink()
        XCTAssertTrue(scrolled.reached(0.422), "scrolling lands on the number, just below the top")
    }

    func testSkippingPastTheReadersSectionIsNotReadingUpToIt() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        XCTAssertFalse(visit.reached(0.3))
        visit.turned()
        visit.jumped()
        XCTAssertFalse(visit.reached(0.6), "the next section's start")
    }

    func testAnUnknownHomeIsNeverReached() {
        var visit = PlaceVisit(home: nil)
        visit.jumped()
        XCTAssertFalse(visit.reached(0.1))
        visit.turned()
        XCTAssertFalse(visit.reached(0.9))
    }

    // MARK: Two devices

    func testAnotherDevicesLaterPlace() {
        let mine = place(at: "2026-12-24T10:00:00Z")
        let theirs = place("res-2", 0.1, at: "2026-12-24T11:00:00.123456789Z")
        XCTAssertEqual(PlaceLogic.remote(theirs, local: mine, moved: false, shownFor: nil), .adopt, "before the page has appeared")
        XCTAssertEqual(PlaceLogic.remote(theirs, local: mine, moved: false, shownFor: 1), .adopt)
        XCTAssertEqual(PlaceLogic.remote(theirs, local: mine, moved: false, shownFor: 9), .offer, "too late to move the page unasked")
        XCTAssertEqual(PlaceLogic.remote(theirs, local: mine, moved: true, shownFor: 1), .offer, "already reading")
    }

    func testAnOlderOrEqualServerPlaceIsIgnored() {
        let mine = place(at: "2026-12-24T10:00:00Z")
        XCTAssertEqual(PlaceLogic.remote(place("res-0", at: "2026-12-24T09:00:00Z"), local: mine, moved: false, shownFor: 0), .ignore)
        XCTAssertEqual(PlaceLogic.remote(place("res-0"), local: mine, moved: false, shownFor: 0), .ignore, "undated")
        XCTAssertEqual(PlaceLogic.remote(place("res-1", 0.31, at: "2026-12-24T12:00:00Z"), local: mine, moved: false, shownFor: 0), .ignore, "the same place")
    }

    func testOnlyAMissingBookMeansNoSavedPlace() {
        XCTAssertTrue(PlaceLogic.meansNoPlace(APIError.status(404)))
        XCTAssertTrue(PlaceLogic.meansNoPlace(APIError.status(410)))
        for code in [400, 408, 429, 500, 502, 503, 504, 511] { XCTAssertFalse(PlaceLogic.meansNoPlace(APIError.status(code)), "\(code)") }
        XCTAssertFalse(PlaceLogic.meansNoPlace(APIError.unauthorized))
        XCTAssertFalse(PlaceLogic.meansNoPlace(APIError.decode("a sign-in page")))
        XCTAssertFalse(PlaceLogic.meansNoPlace(APIError.network("")))
        XCTAssertFalse(PlaceLogic.meansNoPlace(CancellationError()))
    }

    func testWhatWasReadHereSinceIsNeverDroppedUnasked() {
        let known = place("res-1", at: "2026-12-21T10:00:00Z"), read = place("res-4", at: "2026-12-23T10:00:00Z")
        let theirs = place("res-2", at: "2026-12-22T10:00:00Z")
        XCTAssertEqual(PlaceLogic.remote(theirs, local: read, known: known, moved: false, shownFor: 0), .offer, "read on both")
        XCTAssertEqual(PlaceLogic.remote(theirs, local: known, known: known, moved: false, shownFor: 0), .adopt, "read only there")
        XCTAssertEqual(PlaceLogic.remote(known, local: read, known: known, moved: false, shownFor: 0), .ignore, "read only here")
        XCTAssertEqual(PlaceLogic.remote(place("res-3", at: "2026-12-23T11:00:00Z"), local: read, known: known, unsure: [place("res-3")],
                                         moved: false, shownFor: 0), .ignore, "this device's own save, never answered")
    }

    func testALongSectionIsNotOnePlace() {
        let mine = place("res-1", 0.30, at: "2026-12-24T10:00:00Z"), theirs = place("res-1", 0.315, at: "2026-12-24T12:00:00Z")
        XCTAssertEqual(PlaceLogic.remote(theirs, local: mine, moved: true, shownFor: 9, near: PlaceLogic.near(textLength: 20_000)), .ignore)
        XCTAssertEqual(PlaceLogic.remote(theirs, local: mine, moved: true, shownFor: 9, near: PlaceLogic.near(textLength: 800_000)), .offer)
        XCTAssertEqual(PlaceLogic.near(textLength: nil), 0.02)
        let read = place("res-1", 0.315, at: "2026-12-24T11:00:00Z"), other = place("res-1", 0.307, at: "2026-12-24T12:00:00Z")
        XCTAssertEqual(PlaceLogic.remote(other, local: read, known: mine, moved: false, shownFor: 0, near: PlaceLogic.near(textLength: 800_000)),
                       .offer, "eight pages read here are not nothing")
    }

    func testASaveSecondsLaterElsewhereCounts() {
        let mine = place(at: "2026-12-24T10:00:00.1Z")
        XCTAssertEqual(PlaceLogic.remote(place("res-2", at: "2026-12-24T10:00:02Z"), local: mine, moved: false, shownFor: 0), .adopt)
        XCTAssertEqual(PlaceLogic.remote(place("res-2", at: "2026-12-24T10:00:00.1Z"), local: mine, moved: false, shownFor: 0), .ignore)
    }

    func testAPlaceIsFoundByHowFarThroughTheBookItIs() throws {
        let found = try XCTUnwrap(PlaceLogic.section(at: 0.5, lengths: [100, 0, 200, 100]))
        XCTAssertEqual(found.index, 2)
        XCTAssertEqual(found.progression, 0.5, accuracy: 0.001)
        XCTAssertEqual(PlaceLogic.section(at: 1, lengths: [100, 100, 0])?.index, 1)
        XCTAssertNil(PlaceLogic.section(at: 0.5, lengths: [0, 0]))
    }

    func testThePlaceNoteSurvivesBeingStored() throws {
        let note = PlaceNote(known: place(at: "2026-12-24T10:00:00Z"), unsure: [place("res-2")])
        XCTAssertEqual(try JSONDecoder().decode(PlaceNote.self, from: JSONEncoder().encode(note)), note)
    }

    func testALinkBackMayLandAnywhereOnTheScreenLeft() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        XCTAssertFalse(visit.reached(0.95), "the note")
        var far = visit, turned = visit
        visit.followedLink()
        XCTAssertTrue(visit.reached(0.45, screen: 0.04), "a short book: one screen is a lot of it")
        far.followedLink()
        XCTAssertFalse(far.reached(0.5, screen: 0.04), "further than a screen is another note")
        turned.turned()
        XCTAssertFalse(turned.reached(0.45, screen: 0.04), "only for a link")
    }

    func testAHomeWithoutATotalIsReachedByItsSection() {
        var visit = PlaceVisit(home: place(total: nil))
        visit.jumped()
        XCTAssertFalse(visit.reached(0.1, home: 0.3))
        visit.turned()
        XCTAssertFalse(visit.reached(0.2, home: 0.3))
        XCTAssertTrue(visit.reached(0.31, home: 0.3))
    }

    func testTheBooksPageShowsThePlaceJustRead() {
        func book(_ total: Double?, _ read: String?) -> Publication {
            Publication(id: "b", title: "B", activeRevisionId: "r", totalProgression: total, lastReadAt: read)
        }
        let old = book(0.42, "2026-12-24T10:00:00.123456Z"), here = book(0.5, "2026-12-24T11:00:00Z")
        XCTAssertEqual(ShelfLogic.withLatestPlace(old, here: here).totalProgression, 0.5, "the last save has not arrived yet")
        XCTAssertEqual(ShelfLogic.withLatestPlace(here, here: old).totalProgression, 0.5, "read further elsewhere")
        XCTAssertNil(ShelfLogic.withLatestPlace(book(nil, nil), here: book(nil, "2026-12-24T11:00:00Z")).totalProgression, "started over")
        XCTAssertEqual(ShelfLogic.withLatestPlace(old, here: nil), old)
    }

    func testOnlyAPlaceFurtherOnIsGoneToUnasked() {
        XCTAssertTrue(PlaceLogic.mayAdopt(remote: 0.5, local: 0.4))
        XCTAssertFalse(PlaceLogic.mayAdopt(remote: 0.1, local: 0.4), "read back there on purpose, or by someone else")
        XCTAssertTrue(PlaceLogic.mayAdopt(remote: nil, local: 0.4))
    }

    // MARK: Readout and next volume

    func testThePageReadoutSaysWhatItCounts() {
        XCTAssertEqual(PlaceLogic.pageReadout(page: 3, count: 12, chapter: true), "Page 3 of 12 in chapter")
        XCTAssertEqual(PlaceLogic.pageReadout(page: 3, count: 12, chapter: false), "Page 3 of 12")
    }

    func testTheNextVolume() {
        func book(_ id: String, _ series: String?, _ index: Double?) -> Publication {
            Publication(id: id, title: id, seriesTitle: series, seriesIndex: index, activeRevisionId: "r")
        }
        let all = [book("c", "Tides", 3), book("b", "tides ", 2), book("a", "Tides", 1), book("x", "Other", 2), book("n", nil, nil)]
        XCTAssertEqual(SeriesLogic.next(after: all[2], in: all)?.id, "b")
        XCTAssertNil(SeriesLogic.next(after: all[0], in: all), "the last one")
        XCTAssertNil(SeriesLogic.next(after: all[4], in: all), "not in a series")

        let contiguous = SeriesLogic.nextVolume(after: all[2], in: all)
        XCTAssertEqual(contiguous?.book.id, "b")
        XCTAssertNil(contiguous?.missing)
        XCTAssertNil(contiguous?.missingNotice)
        XCTAssertEqual(contiguous?.buttonTitle, "Read Next: b")

        let skippedOne = [book("b2", "Tides", 2), book("b4", "Tides", 4)]
        let gap = SeriesLogic.nextVolume(after: skippedOne[0], in: skippedOne)
        XCTAssertEqual(gap?.book.id, "b4")
        XCTAssertEqual(gap?.missing, 3...3)
        XCTAssertEqual(gap?.missingNotice, "Book 3 isn't in your library")
        XCTAssertEqual(gap?.buttonTitle, "Read Book 4 Anyway")

        let skippedMany = [book("b1", "Tides", 1), book("b4", "Tides", 4)]
        let multi = SeriesLogic.nextVolume(after: skippedMany[0], in: skippedMany)
        XCTAssertEqual(multi?.missing, 2...3)
        XCTAssertEqual(multi?.missingNotice, "Books 2–3 aren't in your library")
        XCTAssertEqual(multi?.buttonTitle, "Read Book 4 Anyway")

        let novella = [book("b1", "Tides", 1), book("b15", "Tides", 1.5), book("b2", "Tides", 2)]
        XCTAssertNil(SeriesLogic.nextVolume(after: novella[0], in: novella)?.missing)
        XCTAssertNil(SeriesLogic.nextVolume(after: novella[1], in: novella)?.missing)

        let gapBeforeHalf = [book("b1", "Tides", 1), book("b25", "Tides", 2.5)]
        let halfGap = SeriesLogic.nextVolume(after: gapBeforeHalf[0], in: gapBeforeHalf)
        XCTAssertEqual(halfGap?.missing, 2...2)
        XCTAssertEqual(halfGap?.missingNotice, "Book 2 isn't in your library")
        XCTAssertEqual(halfGap?.buttonTitle, "Read Book 2.5 Anyway")

        let afterHalf = [book("b15", "Tides", 1.5), book("b3", "Tides", 3)]
        XCTAssertEqual(SeriesLogic.nextVolume(after: afterHalf[0], in: afterHalf)?.missing, 2...2)
        let prequel = [book("b0", "Tides", 0.5), book("b1", "Tides", 1)]
        XCTAssertNil(SeriesLogic.nextVolume(after: prequel[0], in: prequel)?.missing)
        // One without a number may be the volume that seems to be missing.
        let unnumbered = [book("b1", "Tides", 1), book("b3", "Tides", 3), book("bx", "Tides", nil)]
        XCTAssertEqual(SeriesLogic.nextVolume(after: unnumbered[0], in: unnumbered)?.buttonTitle, "Read Next: b3")
        let years = [book("b1", "Tides", 1), book("b2019", "Tides", 2019)]
        XCTAssertNil(SeriesLogic.nextVolume(after: years[0], in: years)?.missingNotice, "a year is no volume")
    }

    // MARK: Reading on somewhere else

    func testFivePagesPastHomeAreReadingOn() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        _ = visit.reached(0.42) // late, from the page being left
        _ = visit.reached(0.6)
        visit.turned()
        for total in [0.61, 0.62, 0.63, 0.64] { XCTAssertFalse(visit.reached(total)); XCTAssertFalse(visit.readOn) }
        XCTAssertFalse(visit.reached(0.63), "a page back")
        XCTAssertFalse(visit.reached(0.64)); XCTAssertFalse(visit.readOn)
        XCTAssertFalse(visit.reached(0.65))
        XCTAssertTrue(visit.readOn)
        visit.jumped()
        XCTAssertFalse(visit.readOn, "another jump starts over")
    }

    /// Find in the section of the place, read to its end and on into the next one, turned or scrolled.
    func testReadingOnIntoTheNextSectionIsReading() {
        for screen in [0, 0.01] {
            var visit = PlaceVisit(home: place())
            visit.jumped()
            func at(_ section: Int, _ total: Double) -> Bool {
                let into = visit.crossed(into: section, total: total)
                _ = visit.reached(total, screen: screen)
                return into
            }
            XCTAssertFalse(at(1, 0.42), "late, from the page being left")
            XCTAssertFalse(at(1, 0.47), "found")
            visit.turned()
            XCTAssertFalse(at(1, 0.48))
            XCTAssertTrue(at(2, 0.5))
            XCTAssertFalse(at(1, 0.49), "back over the edge")
            visit.jumped()
            XCTAssertFalse(at(2, 0.5), "found there, not read on into")
            visit.turned()
            XCTAssertFalse(at(4, 0.8), "not the next one")
        }
    }

    func testSectionsBeforeHomeOrOfNotesAreNotReadOnInto() {
        var early = PlaceVisit(home: place()), notes = PlaceVisit(home: place()), unknown = PlaceVisit(home: nil)
        early.jumped(); notes.jumped(); notes.followedLink(); unknown.jumped()
        early.turned(); unknown.turned()
        for section in 1...3 {
            XCTAssertFalse(early.crossed(into: section, total: Double(section) / 10), "a title page is a section too")
            XCTAssertFalse(notes.crossed(into: section, total: 0.9), "from note to note")
            XCTAssertFalse(unknown.crossed(into: section, total: 0.9), "the place isn't known")
        }
    }

    /// Another device read on meanwhile: its place is home then, and what lies before it isn't read on into.
    func testReadingOnIsMeasuredAgainstAnotherDevicesPlace() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        _ = visit.crossed(into: 1, total: 0.47)
        visit.home = place("res-9", 0.5, total: 0.9)
        visit.jumped()
        _ = visit.crossed(into: 1, total: 0.48)
        visit.turned()
        XCTAssertFalse(visit.crossed(into: 2, total: 0.5))
    }

    func testPagesBeforeHomeOrInTheNotesAreNotReadingOn() {
        var early = PlaceVisit(home: place()), notes = PlaceVisit(home: place())
        early.jumped(); notes.followedLink()
        for i in 0..<9 {
            _ = early.reached(0.1 + Double(i) / 100); _ = notes.reached(0.9 + Double(i) / 100)
            early.turned(); notes.turned()
        }
        XCTAssertFalse(early.readOn)
        XCTAssertFalse(notes.readOn)
    }

    func testScrollingOnCountsScreens() {
        var visit = PlaceVisit(home: place())
        visit.jumped()
        _ = visit.reached(0.6, screen: 0.01)
        visit.turned()
        for i in 1...9 { _ = visit.reached(0.6 + Double(i) / 200, screen: 0.01) }
        XCTAssertFalse(visit.readOn, "four and a half screens in many reports")
        _ = visit.reached(0.65, screen: 0.01)
        XCTAssertTrue(visit.readOn)
    }

    func testOnlyTheEndReadsAsFinished() {
        XCTAssertEqual(PlaceLogic.sent(0.42, atEnd: false), 0.42)
        XCTAssertLessThan(PlaceLogic.sent(0.995, atEnd: false), 0.99, "the ending is still to come")
        XCTAssertEqual(PlaceLogic.sent(0.97, atEnd: true), 1, "a short book's last page begins early")
    }

    func testComingBackToAnOpenBookGoesToTheLaterPlace() {
        let mine = place(at: "2026-12-24T10:00:00Z"), theirs = place("res-2", 0.1, at: "2026-12-24T11:00:00Z")
        XCTAssertEqual(PlaceLogic.remote(theirs, local: mine, known: mine, moved: false, shownFor: nil), .adopt, "however slow the server is")
        XCTAssertEqual(PlaceLogic.remote(theirs, local: mine, known: mine, moved: true, shownFor: nil), .offer, "a page was turned meanwhile")
    }

    /// Every order of reading here, going away, coming back and the server's answer.
    func testComingBackInEveryOrder() {
        let known = place(at: "2026-12-24T10:00:00Z"), theirs = place("res-2", 0.1, at: "2026-12-24T11:00:00Z")
        let start = Date(timeIntervalSince1970: 1000)
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        func answer(_ page: ComingBack, _ remote: PublicationLocator, local: PublicationLocator) -> PlaceLogic.Remote {
            PlaceLogic.remote(remote, local: local, known: known, moved: !page.asFound, shownFor: nil)
        }
        var page = ComingBack()
        XCTAssertFalse(page.asFound, "never left")
        page.touched(at(0)); page.cameBack(at(600))
        XCTAssertEqual(answer(page, theirs, local: known), .adopt, "turned, saved, away, back")
        XCTAssertEqual(answer(page, theirs, local: place("res-1", 0.6, at: "2026-12-24T10:30:00Z")), .offer,
                       "read here while the server couldn't be reached: that isn't dropped unasked")
        XCTAssertEqual(answer(page, known, local: known), .ignore, "nothing was read elsewhere")
        XCTAssertEqual(answer(page, place("res-0", at: "2026-12-24T09:00:00Z"), local: known), .ignore, "nor anything later")
        page.touched(at(601))
        XCTAssertEqual(answer(page, theirs, local: known), .offer, "back, turned, and only then the answer")
        page.cameBack(at(1200))
        XCTAssertEqual(answer(page, theirs, local: known), .adopt, "away and back once more")
        page.touched(at(1200))
        XCTAssertEqual(answer(page, theirs, local: known), .offer, "in the very same moment: asked")
        page.cameBack(at(1800))
        page.checked()
        XCTAssertEqual(answer(page, theirs, local: known), .offer, "asked once more, minutes into the page")
    }

    func testAPlaceFurtherBackIsAskedAbout() {
        XCTAssertTrue(PlaceLogic.mayAdopt(remote: 0.5, local: 0.4))
        XCTAssertFalse(PlaceLogic.mayAdopt(remote: 0.3, local: 0.4), "an old page looked at again, or somebody else's")
    }

    func testPagesLeft() {
        XCTAssertEqual(PlaceLogic.pagesLeft(6), "6 pages left in chapter")
        XCTAssertEqual(PlaceLogic.pagesLeft(1), "1 page left in chapter")
        XCTAssertEqual(PlaceLogic.pagesLeft(0), "Last page in chapter")
    }

    func testAChapterPickedFarIntoAnUnopenedBookIsOnlyLookedAt() {
        XCTAssertTrue(PlaceLogic.onlyLooks(finished: false, from: nil, to: 0.3), "all before it would count as read")
        XCTAssertFalse(PlaceLogic.onlyLooks(finished: false, from: nil, to: 0.04), "past the title pages: reading begins there")
        XCTAssertTrue(PlaceLogic.onlyLooks(finished: false, from: 0.4, to: 0.42), "a book being read keeps its place")
        XCTAssertFalse(PlaceLogic.onlyLooks(finished: true, from: 1, to: 0.3))
        XCTAssertFalse(PlaceLogic.onlyLooks(finished: false, from: nil, to: nil))
    }

    func testStartingOverForgetsWhatWasToldUpToTheOldPlace() throws {
        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for id in ["b-1", "b-2"] {
            for name in BookKept.place + BookKept.told + ["series", "brief-afterword"] { store.write(1, key: "\(name):\(id)") }
        }
        let answers = #"[{"id":"x","question":"q","status":"done","citations":[{"number":1,"publicationId":"b-1"}]},{"id":"y","question":"q","status":"done","citations":[{"number":1,"publicationId":"b-2"}]}]"#
        store.write(try JSONDecoder().decode([LibraryAnswer].self, from: Data(answers.utf8)), key: "library-asks")
        store.forgetPlace(of: "b-1", later: ["b-2"])
        for name in BookKept.place + BookKept.told {
            XCTAssertNil(store.read(Int.self, key: "\(name):b-1"), name)
            XCTAssertNotNil(store.read(Int.self, key: "\(name):b-2"), "\(name) of another book stays")
        }
        XCTAssertNotNil(store.read(Int.self, key: "series:b-1"), "the volumes before it are as read as they were")
        XCTAssertNil(store.read(Int.self, key: "series:b-2"), "a later volume's story so far tells this one's")
        XCTAssertNotNil(store.read(Int.self, key: "brief-afterword:b-1"), "starting over doesn't undo finished")
        XCTAssertEqual(store.read([LibraryAnswer].self, key: "library-asks")?.map(\.id), ["y"])
    }

    func testAJumpOverMuchOfTheBookIsASkip() {
        XCTAssertTrue(PlaceLogic.skips(from: 0.43, to: 0.67), "from the second part to the third")
        XCTAssertFalse(PlaceLogic.skips(from: 0.43, to: 0.47), "the next chapter")
        XCTAssertFalse(PlaceLogic.skips(from: 0.9, to: 0.2), "back is no skip")
        var visit = PlaceVisit(home: place())
        visit.jumped()
        _ = visit.reached(0.67)
        visit.turned()
        _ = visit.reached(0.7)
        XCTAssertEqual(visit.landed, 0.67)
    }
}
