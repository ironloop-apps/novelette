import XCTest
@testable import Novelette

final class MarginNotesTests: XCTestCase {
    private func note(_ position: Int, _ anchor: String, _ start: Int? = nil, text: String = "A note.") -> MarginNote {
        MarginNote(position: position, anchor: anchor, start: start, kind: "word", text: text)
    }

    func testDecodesAsTheServerSends() throws {
        let json = """
        {"publicationId": "b1", "notes": [
          {"position": 4, "resourceId": "r4", "anchor": "athanor", "start": 812, "end": 819, "kind": "word", "text": "A furnace.", "model": "claude"},
          {"position": 4, "resourceId": "r4", "anchor": "the green coat", "start": 90, "end": 104, "kind": "earlier", "text": "Edda's.",
           "earlier": {"position": 1, "resourceId": "r1", "section": "Two", "quote": "a coat the green of old bottles"}},
          {"position": 5, "anchor": "x", "kind": "something new", "text": "Still a note."}]}
        """
        let notes = try XCTUnwrap(JSONDecoder().decode(MarginNoteList.self, from: Data(json.utf8)).notes)
        XCTAssertEqual(notes.map(\.title), ["Word", "Met Before", "Note"])
        XCTAssertEqual(notes[1].earlier?.quote, "a coat the green of old bottles")
        var shelf = MarginNoteShelf()
        shelf.take(notes)
        XCTAssertEqual(shelf.notes.map(\.anchor), ["the green coat", "athanor", "x"], "in the order they stand in the book")
        XCTAssertEqual(try JSONDecoder().decode(MarginNoteShelf.self, from: JSONEncoder().encode(shelf)), shelf, "kept for offline")
        XCTAssertNil(try JSONDecoder().decode(MarginNoteList.self, from: Data("{}".utf8)).notes)
    }

    func testASectionAskedAboutIsReplacedAndTheOthersStay() {
        var shelf = MarginNoteShelf()
        shelf.take([note(1, "a"), note(2, "b", 5)])
        shelf.take([note(2, "b", 5), note(2, "c", 9), note(3, "not asked about")], position: 2)
        XCTAssertEqual(shelf.notes.map(\.anchor), ["a", "b", "c"])
        shelf.take([], position: 2)
        XCTAssertEqual(shelf.notes.map(\.anchor), ["a"], "taken back by the server")
        shelf.take([note(1, "a"), note(1, "a"), note(1, " "), note(1, "d", text: "")])
        XCTAssertEqual(shelf.notes.map(\.anchor), ["a"], "once, and only what says something")
        shelf.take([])
        XCTAssertEqual(shelf.notes, [], "started over: nothing is known again")
    }

    func testAskedAboutEveryPageReadAndNoOftener() {
        var reach = MarginNoteReach()
        XCTAssertEqual(reach.next(position: 3, progression: 0.1, length: 20_000), .all, "on opening")
        XCTAssertEqual(reach.next(position: 3, progression: 0.11, length: 20_000), .nothing)
        XCTAssertEqual(reach.next(position: 3, progression: 0.14, length: 20_000), .section(3), "a page further")
        XCTAssertEqual(reach.next(position: 3, progression: 0.14, length: 20_000), .nothing)
        XCTAssertEqual(reach.next(position: 4, progression: 0, length: nil), .all, "the section left is read to its end")
        reach.missed()
        XCTAssertEqual(reach.next(position: 4, progression: 0, length: nil), .all, "it didn't get through")
    }

    func testTheSwitchWaitsForAServerThatHasIt() throws {
        let old = try JSONDecoder().decode(AISwitches.self, from: Data(#"{"enabled":true,"features":{}}"#.utf8))
        XCTAssertFalse(old.on(.marginNotes))
        XCTAssertFalse(old.on(.clues))
        let new = try JSONDecoder().decode(AISwitches.self, from: Data(#"{"enabled":true,"features":{"marginNotes":true,"clues":false}}"#.utf8))
        XCTAssertTrue(new.on(.marginNotes))
        XCTAssertFalse(new.on(.clues))
    }
}
