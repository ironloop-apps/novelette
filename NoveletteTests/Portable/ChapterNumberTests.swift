import XCTest
@testable import Novelette

final class ChapterNumberTests: XCTestCase {
    private func chapter(_ title: String, _ number: Double) throws -> ChapterSummary {
        let json = #"{"id":"c","novelId":"n","title":"\#(title)","number":\#(number)}"#
        return try JSONDecoder().decode(ChapterSummary.self, from: Data(json.utf8))
    }

    func testTitleThatLeadsWithItsNumber() throws {
        for title in ["Chapter 12: The Bell", "Chapter 12", "chapter12", "Ch. 12 - Ash", "Ch 12", "12 - The Bell", "12. The Bell", "#12 Return", "Episode 12"] {
            XCTAssertTrue(try chapter(title, 12).titleShowsNumber, title)
        }
    }

    func testTitleWithoutItsNumber() throws {
        for title in ["The Bell", "Chapter 120: Later", "Chapter 1: Start", "121 Wonders", "Part 12"] {
            XCTAssertFalse(try chapter(title, 12).titleShowsNumber, title)
        }
        XCTAssertTrue(try chapter("Chapter 12.5 Interlude", 12.5).titleShowsNumber)
    }
}
