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

    private let left = CastMapReturn(spot: .init(scale: 1.8, originX: -40, originY: -20, viewWidth: 700, viewHeight: 900), chosen: .person("Wren Halloway"),
                                     path: [.closeUp("Wren Halloway")], closeUps: ["Wren Halloway": "The clerk"], kinds: [.worksFor])
    private func home(_ total: Double) -> PublicationLocator { PublicationLocator(revisionId: "r", resourceId: "s", progression: 0.5, totalProgression: total) }

    func testTheMiddleOfWhatWasSeen() throws {
        let middle = try XCTUnwrap(CastMapReturn.Spot(scale: 2, originX: -120, originY: -80, viewWidth: 800, viewHeight: 600).middle)
        XCTAssertEqual(middle.x, 260)
        XCTAssertEqual(middle.y, 190)
        // Drawn out for an iPad on its side, it is still the same place of the map.
        let wide = WholeMap.Fit(stretchX: 1.6, stretchY: 1, moveX: 30, moveY: -10), at = MapShape.Point(x: 320, y: 210), seen = wide.of(at)
        let spot = CastMapReturn.Spot(scale: 2, originX: 400 - seen.x * 2, originY: 300 - seen.y * 2, viewWidth: 800, viewHeight: 600, fit: wide)
        let back = try XCTUnwrap(spot.middle)
        XCTAssertEqual(back.x, at.x, accuracy: 0.001); XCTAssertEqual(back.y, at.y, accuracy: 0.001)
        XCTAssertEqual(try JSONDecoder().decode(CastMapReturn.Spot.self, from: JSONEncoder().encode(spot)), spot)
        XCTAssertNil(CastMapReturn.Spot(scale: 0, originX: 0, originY: 0, viewWidth: 800, viewHeight: 600).middle)
        XCTAssertNil(CastMapReturn.Spot(scale: 1.5, originX: 0, originY: 0, viewWidth: 0, viewHeight: 600).middle)
        XCTAssertNil(CastMapReturn.Spot(scale: 1.5, originX: 0, originY: 0, viewWidth: 800, viewHeight: -1).middle)
    }

    func testWhoWasChosenIsFoundByName() {
        let cast = sampleCast()
        XCTAssertEqual(left.personIndex(named: "wren halloway", in: cast).map { cast.people[$0].name }, "Wren Halloway")
        XCTAssertNotNil(left.tieIndex(between: "the clerk", and: "WREN HALLOWAY", in: cast))
        XCTAssertNil(left.tieIndex(between: "The clerk", and: "Corin Halloway", in: cast))
        XCTAssertEqual(CastMapReturn(closeUps: ["Wren Halloway": "corin halloway", "The clerk": "Nobody"]).chosenCloseUps(in: cast), ["Wren Halloway": "Corin Halloway"])
    }

    func testTheVisitKeepsTheMap() {
        var visit = PlaceVisit(home: home(0.5), map: left)
        visit.jumped()
        XCTAssertEqual(visit.map, left, "looking further from there still leads back to it")
        var later = left
        later.path = []
        visit.jumped(from: later)
        XCTAssertEqual(visit.map, later, "left again from another place")
        XCTAssertNil(PlaceVisit(home: home(0.5)).map)
    }

    func testEscapePutsOneThingAwayAtATime() {
        func next(_ searching: Bool = false, _ path: [CastMapReturn.Step] = [], _ closeUps: [String: String] = [:], _ chosen: Bool = false) -> CastMapEscape {
            CastMapEscape.next(searching: searching, path: path, closeUps: closeUps, chosen: chosen)
        }
        XCTAssertEqual(next(), .close)
        XCTAssertEqual(next(false, [], [:], true), .choice)
        XCTAssertEqual(next(true, [], [:], true), .search, "what is being typed first")
        XCTAssertEqual(next(true, [.list], [:], true), .page, "the page over the map, whatever the map has open")
        XCTAssertEqual(next(false, [.list, .closeUp("A")], ["A": "B"], true), .closeUpChoice("A"))
        XCTAssertEqual(next(false, [.closeUp("A"), .card("B")], ["A": "B"], true), .page)
    }
}
