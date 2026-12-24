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

    // MARK: Readout and next volume

    func testThePageReadoutSaysWhatItCounts() {
        XCTAssertEqual(PlaceLogic.pageReadout(page: 3, count: 12, section: true), "Page 3 of 12 in section")
        XCTAssertEqual(PlaceLogic.pageReadout(page: 3, count: 12, section: false), "Page 3 of 12")
    }

    func testTheNextVolume() {
        func book(_ id: String, _ series: String?, _ index: Double?) -> Publication {
            Publication(id: id, title: id, seriesTitle: series, seriesIndex: index, activeRevisionId: "r")
        }
        let all = [book("c", "Tides", 3), book("b", "tides ", 2), book("a", "Tides", 1), book("x", "Other", 2), book("n", nil, nil)]
        XCTAssertEqual(SeriesLogic.next(after: all[2], in: all)?.id, "b")
        XCTAssertNil(SeriesLogic.next(after: all[0], in: all), "the last one")
        XCTAssertNil(SeriesLogic.next(after: all[4], in: all), "not in a series")
    }
}
