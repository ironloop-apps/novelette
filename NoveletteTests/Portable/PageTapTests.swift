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
}
