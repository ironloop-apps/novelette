import XCTest
@testable import Novelette

final class UnsentPlacesTests: XCTestCase {
    private func place(_ resource: String = "res-1", _ progression: Double = 0.3, total: Double? = 0.4, at: String? = nil) -> PublicationLocator {
        PublicationLocator(revisionId: "r1", resourceId: resource, progression: progression, totalProgression: total, updatedAt: at)
    }
    private func book(_ id: String, total: Double?, read: String? = nil) -> Publication {
        Publication(id: id, title: id, activeRevisionId: "r1", totalProgression: total, lastReadAt: read)
    }

    func testTheListHoldsAnIdOnce() {
        var list = UnsentPlaces()
        list.add("b"); list.add("b"); list.add("c")
        XCTAssertEqual(list.ids, ["b", "c"])
        list.drop("b")
        XCTAssertEqual(list.ids, ["c"])
        let back = try? JSONDecoder().decode(UnsentPlaces.self, from: JSONEncoder().encode(list))
        XCTAssertEqual(back, list)
    }

    func testOursGoesOverTheServersPlaceWeLastKnew() {
        let known = place("res-1", 0.2, at: "2026-12-01T10:00:00Z")
        let ours = place("res-1", 0.6, at: "2026-12-02T10:00:00Z")
        let note = PlaceNote(known: known, unsure: [])
        XCTAssertEqual(UnsentPlaces.replay(remote: known, ours: ours, note: note), .send)
    }

    func testAnotherDevicesLaterPlaceIsLeftForTheOffer() {
        let known = place("res-1", 0.2, at: "2026-12-01T10:00:00Z")
        let ours = place("res-1", 0.6, at: "2026-12-02T10:00:00Z")
        let theirs = place("res-2", 0.1, at: "2026-12-02T09:00:00Z")
        XCTAssertEqual(UnsentPlaces.replay(remote: theirs, ours: ours, note: PlaceNote(known: known, unsure: [])), .leave)
    }

    func testOurOwnEarlierSendThatWasNeverAnsweredIsOurs() {
        let known = place("res-1", 0.2, at: "2026-12-01T10:00:00Z")
        let earlier = place("res-1", 0.4, at: "2026-12-02T08:00:00Z")
        let ours = place("res-1", 0.6, at: "2026-12-02T10:00:00Z")
        XCTAssertEqual(UnsentPlaces.replay(remote: earlier, ours: ours, note: PlaceNote(known: known, unsure: [earlier])), .send)
    }

    func testTheServerHavingItAlreadyDropsIt() {
        let ours = place("res-1", 0.6, at: "2026-12-02T10:00:00Z")
        XCTAssertEqual(UnsentPlaces.replay(remote: place("res-1", 0.6, at: "2026-12-02T10:00:01Z"), ours: ours, note: nil), .drop)
    }

    func testNoPlaceOnTheServer() {
        let ours = place(at: "2026-12-02T10:00:00Z")
        XCTAssertEqual(UnsentPlaces.replay(remote: nil, ours: ours, note: nil), .send, "never had one")
        let start = place("res-1", 0, at: "1970-01-01T00:00:00Z")
        XCTAssertEqual(UnsentPlaces.replay(remote: nil, ours: ours, note: PlaceNote(known: start, unsure: [])), .send, "known only as the start")
        let had = place("res-1", 0.2, at: "2026-12-01T10:00:00Z")
        XCTAssertEqual(UnsentPlaces.replay(remote: nil, ours: ours, note: PlaceNote(known: had, unsure: [])), .leave, "cleared elsewhere")
    }

    func testTheShelfShowsOursUntilTheServerHasIt() {
        var list = UnsentPlaces()
        list.add("a"); list.add("b")
        let places = ["a": place(total: 0.7, at: "2026-12-02T10:00:00Z"), "b": place(total: 0.5, at: "2026-12-02T10:00:00Z")]
        let shelf = [book("a", total: 0.2, read: "2026-12-01T10:00:00Z"), book("b", total: 0.9, read: "2026-12-03T10:00:00Z"), book("c", total: 0.1)]
        let shown = list.applied(to: shelf, places: places)
        XCTAssertEqual(shown[0].totalProgression, 0.7)
        XCTAssertEqual(shown[0].lastReadAt, "2026-12-02T10:00:00Z")
        XCTAssertEqual(shown[1].totalProgression, 0.9, "read later on another device")
        XCTAssertEqual(shown[2].totalProgression, 0.1, "not waiting")
        XCTAssertEqual(UnsentPlaces().applied(to: shelf, places: places), shelf)
    }

    func testAPlaceAtTheEndIsSentAsTheEnd() {
        XCTAssertEqual(UnsentPlaces.sentTotal(1), 1)
        XCTAssertEqual(UnsentPlaces.sentTotal(0.995), 0.989)
        XCTAssertEqual(UnsentPlaces.sentTotal(0.4), 0.4)
    }
}
