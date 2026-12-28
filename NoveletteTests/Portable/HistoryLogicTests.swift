import XCTest
@testable import Novelette

final class HistoryLogicTests: XCTestCase {
    func testSearch() {
        var rows = [row("a", "2026-12-22", last: "a9"), row("b", "2026-12-21", last: "b1"), row("a", "2026-12-20", last: "a4")]
        rows[0].novelTitle = "The Café at Tide's End"; rows[1].novelTitle = "Iron Owl Academy"; rows[2].novelTitle = "The Café at Tide's End"
        rows[0].lastChapterTitle = "Chapter 9: The Bell"; rows[2].lastChapterTitle = "Chapter 4"
        XCTAssertEqual(HistoryLogic.matching(rows, " ").count, 3)
        XCTAssertEqual(HistoryLogic.matching(rows, "cafe TIDE").map(\.day), ["2026-12-22", "2026-12-20"], "every day of it, newest first")
        XCTAssertEqual(HistoryLogic.matching(rows, "cafe bell").map(\.day), ["2026-12-22"], "a chapter by its name")
        XCTAssertTrue(HistoryLogic.matching(rows, "owl cafe").isEmpty, "all the words, in one row")
    }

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

    func testMorePagesAreTakenFromTheFirstWhenOnlyItIsLoadedOrALoadFailed() {
        XCTAssertTrue(HistoryLogic.hasMore(afterMerge: true, pagesLoaded: 1, stopped: false, was: false), "the copy kept, or only the first page")
        XCTAssertTrue(HistoryLogic.hasMore(afterMerge: true, pagesLoaded: 3, stopped: true, was: false), "a failed load stopped it")
        XCTAssertFalse(HistoryLogic.hasMore(afterMerge: true, pagesLoaded: 3, stopped: false, was: false), "it ended on its own")
        XCTAssertTrue(HistoryLogic.hasMore(afterMerge: false, pagesLoaded: 3, stopped: false, was: true), "more pages were loaded than the first knows")
        XCTAssertFalse(HistoryLogic.hasMore(afterMerge: nil, pagesLoaded: 1, stopped: false, was: true))
    }
}
