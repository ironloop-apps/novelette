import XCTest
@testable import Novelette

final class PageTapTests: XCTestCase {
    typealias Answer = PageTap.Answer

    func testATapBesideTheTextTurnsThePageThoughACardShows() {
        XCTAssertEqual(PageTap.answer(.next, card: .opening, controls: false), Answer(closesCard: true, then: .next))
        XCTAssertEqual(PageTap.answer(.previous, card: .opening, controls: false), Answer(closesCard: true, then: .previous))
        XCTAssertEqual(PageTap.answer(.chrome, card: .opening, controls: false), Answer(closesCard: true, then: nil), "in the middle it only closes the card")
        for zone in [TapZones.Action.next, .previous, .chrome] {
            XCTAssertEqual(PageTap.answer(zone, card: .opening, controls: true), Answer(closesCard: true, then: nil), "with the controls up no tap turns")
        }
    }

    func testAtTheEndOnlyTheWayBackTurns() {
        XCTAssertEqual(PageTap.answer(.next, card: .end, controls: false), Answer(closesCard: true, then: nil), "it would bring the card up again")
        XCTAssertEqual(PageTap.answer(.previous, card: .end, controls: false), Answer(closesCard: true, then: .previous))
    }

    func testWithoutACardAllStaysAsItWas() {
        for zone in [TapZones.Action.next, .previous, .chrome] {
            XCTAssertEqual(PageTap.answer(zone, controls: false), Answer(then: zone))
            XCTAssertEqual(PageTap.answer(zone, controls: true), Answer(then: .chrome), "it puts the controls away")
        }
    }

    func testATurnAtTheEdgeDoesNotWaitForASecondTapOnThePicture() {
        XCTAssertFalse(PageTap.waits(onPictureAt: 0.95, turns: true))
        XCTAssertFalse(PageTap.waits(onPictureAt: 0.1, turns: true))
        XCTAssertTrue(PageTap.waits(onPictureAt: 0.5, turns: true), "in the middle column below, or two taps there would turn back")
        XCTAssertTrue(PageTap.waits(onPictureAt: 0.95, turns: false), "the controls going away can wait")
    }

    func testEscapePutsAwayWhatIsOverThePageFirst() {
        XCTAssertEqual(PageEscape.first(words: true, look: true, card: true), .words)
        XCTAssertEqual(PageEscape.first(words: false, look: true, card: true), .look)
        XCTAssertEqual(PageEscape.first(words: false, look: false, card: true), .card)
        XCTAssertEqual(PageEscape.first(words: false, look: false, card: false), .close)
    }
}
