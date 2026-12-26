import XCTest
@testable import Novelette

final class CastMapReturnTests: XCTestCase {
    private func sampleCast() -> Cast {
        let relations = PublicationRelations(upto: 2, edges: [
            .init(a: "Wren Halloway", b: "The clerk", kind: "works-for"),
            .init(a: "Wren Halloway", b: "Corin Halloway", kind: "family"),
        ])
        let who = PublicationWho(upto: 2, items: [
            .init(name: "Wren Halloway", description: "Mapmaker.", mentions: 10, kind: "person"),
            .init(name: "The clerk", description: "Brings commissions.", mentions: 6, kind: "person"),
            .init(name: "Corin Halloway", description: "Brother.", mentions: 4, kind: "person"),
        ])
        return CastMapLogic.cast(relations: relations, who: who)
    }

    func testSnapshotRoundTripsAndResolvesVisibleRect() throws {
        let snapshot = CastMapReturn(
            spot: CastMapReturn.Spot(scale: 2.0, originX: -120, originY: -80, viewWidth: 800, viewHeight: 600),
            chosen: .person("Wren Halloway"),
            path: [.closeUp("Wren Halloway")],
            closeUpChosen: "The clerk",
            kinds: [.worksFor, .family]
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(CastMapReturn.self, from: data)
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.spot?.visibleRect, MapShape.Rect(x: 60, y: 40, width: 400, height: 300))
    }

    func testZeroOrNegativeSpotHasNoVisibleRect() {
        XCTAssertNil(CastMapReturn.Spot(scale: 0, originX: 0, originY: 0, viewWidth: 800, viewHeight: 600).visibleRect)
        XCTAssertNil(CastMapReturn.Spot(scale: 1.5, originX: 0, originY: 0, viewWidth: 0, viewHeight: 600).visibleRect)
        XCTAssertNil(CastMapReturn.Spot(scale: 1.5, originX: 0, originY: 0, viewWidth: 800, viewHeight: -1).visibleRect)
    }

    func testResolvesChosenPersonTieAndCloseUpInCast() {
        let cast = sampleCast()
        let state = CastMapReturn(chosen: .tie("the clerk", "WREN HALLOWAY"), closeUpChosen: "corin halloway")
        XCTAssertEqual(state.personIndex(named: "wren halloway", in: cast), 0)
        XCTAssertNotNil(state.tieIndex(between: "the clerk", and: "WREN HALLOWAY", in: cast))
        XCTAssertNil(state.tieIndex(between: "The clerk", and: "Corin Halloway", in: cast))
        XCTAssertEqual(state.resolvedCloseUpChosen(in: cast), "Corin Halloway")
        XCTAssertNil(CastMapReturn(closeUpChosen: "Nobody").resolvedCloseUpChosen(in: cast))
    }

    func testVisitReturnsSavedMapOnceAndForgetsWhenReadingOn() {
        let saved = CastMapReturn(
            spot: CastMapReturn.Spot(scale: 1.8, originX: -40, originY: -20, viewWidth: 700, viewHeight: 900),
            chosen: .person("Wren Halloway"),
            path: [.closeUp("Wren Halloway")],
            closeUpChosen: "The clerk",
            kinds: [.worksFor]
        )

        var returning = CastMapVisit()
        returning.arm(saved)
        returning.jumpStarted(alreadyVisiting: false)
        XCTAssertTrue(returning.hasPendingReturn)
        XCTAssertEqual(returning.returnToReadingPage(), saved)
        XCTAssertFalse(returning.hasPendingReturn)
        XCTAssertNil(returning.returnToReadingPage(), "consumed on return")

        var readOn = CastMapVisit()
        readOn.arm(saved)
        readOn.jumpStarted(alreadyVisiting: false)
        readOn.readOn()
        XCTAssertFalse(readOn.hasPendingReturn)
        XCTAssertNil(readOn.returnToReadingPage(), "reading on forgets the map")

        var nestedJump = CastMapVisit()
        nestedJump.arm(saved)
        nestedJump.jumpStarted(alreadyVisiting: false)
        nestedJump.jumpStarted(alreadyVisiting: true)
        XCTAssertEqual(nestedJump.returnToReadingPage(), saved, "jumping further inside the same visit keeps it")

        var unrelated = CastMapVisit()
        unrelated.arm(saved)
        unrelated.jumpStarted(alreadyVisiting: false)
        unrelated.jumpStarted(alreadyVisiting: false)
        XCTAssertNil(unrelated.returnToReadingPage(), "an unrelated jump forgets the previous map")
    }
}
