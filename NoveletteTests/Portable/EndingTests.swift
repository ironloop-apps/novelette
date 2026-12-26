import XCTest
@testable import Novelette

final class EndingTests: XCTestCase {
    private let all: Set<AIFeature> = [.afterword, .clues, .theories]

    private func clues(_ json: String) throws -> BookClues { try JSONDecoder().decode(BookClues.self, from: Data(json.utf8)) }

    func testCluesAreOnlySpokenOfWhenThereAreSome() throws {
        let ready = try clues("""
        {"status": "ready", "why": "a murder", "model": "claude", "clues": [
          {"planted": {"position": 2, "resourceId": "r2", "section": "Two", "progression": 0.31, "quote": "He had no umbrella."}, "took": "Careless.", "meant": "He never went out.",
           "shown": {"position": 9, "resourceId": "r9", "section": "Nine", "progression": 0.8, "quote": "Your coat was dry."}}]}
        """)
        XCTAssertEqual(ready.ready.count, 1)
        XCTAssertEqual(ready.ready[0].planted.locator?.highlight, "He had no umbrella.")
        XCTAssertEqual(ready.ready[0].shown?.locator?.progression, 0.8)
        let early = try clues(#"{"status": "not_yet", "clues": []}"#), none = try clues(#"{"status": "none", "why": "A plain tale.", "clues": []}"#)
        for silent in [early, none, try clues(#"{"status": "writing"}"#), try clues(#"{"status": "missing"}"#)] {
            XCTAssertEqual(silent.ready, [])
            XCTAssertEqual(EndingLogic.parts(on: all, clues: silent, theories: 0, hasNext: false), [.ending], silent.status)
        }
        // Whatever came with it, nothing is shown of a book that isn't finished.
        var leaking = ready
        leaking.status = "not_yet"
        XCTAssertEqual(leaking.ready, [])
    }

    func testWhatIsOnTheLastScreen() throws {
        let ready = try clues(#"{"status": "ready", "clues": [{"planted": {"position": 0}, "took": "a", "meant": "b"}]}"#)
        XCTAssertEqual(EndingLogic.parts(on: all, clues: ready, theories: 2, hasNext: true), [.ending, .clues, .theories, .next])
        XCTAssertEqual(EndingLogic.parts(on: all, clues: nil, theories: 0, hasNext: true), [.ending, .next])
        XCTAssertEqual(EndingLogic.parts(on: [], clues: ready, theories: 3, hasNext: false), [], "switched off, not even the clues")
        XCTAssertFalse(EndingLogic.hasScreen(on: [], theories: 3, hasNext: false))
        XCTAssertTrue(EndingLogic.hasScreen(on: [], theories: 0, hasNext: true), "a next volume needs no AI")
    }

    func testTheEndCardOffersTheNextBookWithoutFinishing() {
        XCTAssertEqual(EndingLogic.nextDoor(hasNextVolume: true, picks: true), .volume, "the volume before the picks")
        XCTAssertEqual(EndingLogic.nextDoor(hasNextVolume: false, picks: true), .picks)
        XCTAssertNil(EndingLogic.nextDoor(hasNextVolume: false, picks: false))
    }

    func testTheEndCardKeepsRoomForWhatMayComeLate() {
        XCTAssertTrue(EndingLogic.reservesNextDoor(inSeries: true, hasNextVolume: false, picks: false, loaded: false), "the library may not have loaded")
        XCTAssertFalse(EndingLogic.reservesNextDoor(inSeries: true, hasNextVolume: false, picks: false, loaded: true), "the last volume")
        XCTAssertTrue(EndingLogic.reservesNextDoor(inSeries: false, hasNextVolume: false, picks: true, loaded: true))
        XCTAssertFalse(EndingLogic.reservesNextDoor(inSeries: false, hasNextVolume: false, picks: false, loaded: false), "a lone book with nothing to offer")
    }

    func testHintsHaveTheirPlaces() throws {
        let json = """
        {"title": "Hints along the way", "text": "- The ladder…\\n- The frost…", "items": [
          {"text": "The ladder…", "place": {"position": 5, "sectionLabel": "Part 2", "quote": "The ladder was never brought back.", "locator": {}}}, {"text": "The frost…"}]}
        """
        let part = try JSONDecoder().decode(BookBrief.Part.self, from: Data(json.utf8))
        XCTAssertEqual(part.items?.map { $0.place?.position }, [5, nil])
        XCTAssertNil(try JSONDecoder().decode(BookBrief.Part.self, from: Data(#"{"title": "a", "text": "b"}"#.utf8)).items, "the places are found later")
    }
}
