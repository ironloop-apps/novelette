import XCTest
@testable import Novelette

final class HistoryLogicTests: XCTestCase {
    private func row(_ novel: String, _ day: String, last: String?) -> HistoryGroup {
        HistoryGroup(day: day, novelId: novel, novelTitle: novel, source: "s", chapterCount: 1, lastChapterId: last, lastReadAt: day)
    }

    func testTheLatestDayGoesOnFromThePlace() {
        let rows = [row("a", "2026-12-26", last: "a9"), row("b", "2026-12-26", last: "b2"), row("a", "2026-12-25", last: "a4")]
        XCTAssertEqual(HistoryLogic.resume(rows[0], in: rows, place: "a10"), "a10", "not the last page of a finished chapter")
        XCTAssertEqual(HistoryLogic.resume(rows[0], in: rows, place: nil), "a9")
        XCTAssertEqual(HistoryLogic.resume(rows[2], in: rows, place: "a10"), "a4", "an earlier day is about that day")
        XCTAssertNil(HistoryLogic.resume(row("c", "2026-12-20", last: nil), in: [], place: nil))
    }
}
