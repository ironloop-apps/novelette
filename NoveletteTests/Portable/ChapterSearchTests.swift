import XCTest
@testable import Novelette

final class ChapterSearchTests: XCTestCase {
    private func list(_ titles: [(Double, String)]) -> [ChapterSummary] {
        titles.map { ChapterSummary(id: $0.0.chapterLabel, novelId: "n", title: $0.1, number: $0.0) }
    }

    func testNumbers() {
        let l = list([(3120, "Later"), (312.5, "Side Story"), (312, "The Gate"), (31, "Thirty-one"), (9, "The 312 Steps")])
        XCTAssertEqual(ChapterSearch.find("312", in: l).map(\.id), ["312", "3120", "312.5", "9"])
        XCTAssertEqual(ChapterSearch.find("chapter 31", in: l).map(\.id).first, "31")
        XCTAssertEqual(ChapterSearch.find(" ", in: l).count, 5)
    }

    func testWords() {
        let l = list([(1, "The Café at Night"), (2, "Night Watch"), (3, "Morning")])
        XCTAssertEqual(ChapterSearch.find("cafe night", in: l).map(\.id), ["1"])
        XCTAssertEqual(ChapterSearch.find("NIGHT", in: l).map(\.id), ["1", "2"])
        XCTAssertTrue(ChapterSearch.find("noon", in: l).isEmpty)
    }
}
