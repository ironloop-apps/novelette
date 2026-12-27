import XCTest
@testable import Novelette

final class DownloadRulesTests: XCTestCase {
    private func says(_ count: DownloadCount, _ pending: Int) -> String? {
        count.place(pending: pending).map { "\($0.at) of \($0.of)" }
    }

    func testThreeOfTen() {
        var count = DownloadCount()
        XCTAssertNil(says(count, 0))
        count.added(10, pending: 0)
        XCTAssertEqual(says(count, 10), "1 of 10")
        XCTAssertEqual(says(count, 8), "3 of 10")
        count.added(5, pending: 8)
        XCTAssertEqual(says(count, 13), "3 of 15", "more on the way")
        count.removed(4)
        XCTAssertEqual(says(count, 9), "3 of 11", "one novel's taken out")
        XCTAssertEqual(says(count, 1), "11 of 11")
        XCTAssertNil(says(count, 0))
        count.added(2, pending: 0)
        XCTAssertEqual(says(count, 2), "1 of 2", "from the start again")
    }

    func testAfterALaunch() {
        var count = DownloadCount()
        XCTAssertEqual(says(count, 7), "1 of 7", "what was done before isn't known any more")
        count.added(3, pending: 7)
        XCTAssertEqual(says(count, 10), "1 of 10")
    }

    func testPill() {
        XCTAssertNil(DownloadPill(place: nil, waiting: false, books: 0))
        XCTAssertEqual(DownloadPill(place: (3, 10), waiting: false, books: 1)?.text, "3 of 10")
        XCTAssertEqual(DownloadPill(place: (3, 10), waiting: true, books: 0)?.text, "8 waiting")
        XCTAssertEqual(DownloadPill(place: nil, waiting: false, books: 2)?.text, "2 books")
        XCTAssertEqual(DownloadPill(place: nil, waiting: false, books: 1)?.spoken, "Downloading 1 book")
    }

    func testEveryDownloadSaysToStay() {
        XCTAssertEqual(DownloadRules.said(0), "Nothing new to download")
        XCTAssertEqual(DownloadRules.said(1), "1 chapter queued. Keep Novelette open until it's done.")
        XCTAssertTrue(DownloadRules.said(10).hasPrefix("10 chapters queued. "))
    }

    func testFiveStaysTheDefault() {
        XCTAssertEqual(DownloadRules.kept(nil), 5)
        XCTAssertEqual(DownloadRules.kept(0), 5)
        XCTAssertEqual(DownloadRules.kept(10), 10)
        XCTAssertTrue(DownloadRules.keptChoices.contains(DownloadRules.keptDefault))
    }

    func testHowManyAreKept() {
        XCTAssertEqual(DownloadRules.kept(next: 5, before: 0, unread: [40, 2, 0, nil]), 12)
        XCTAssertEqual(DownloadRules.kept(next: 20, before: 3, unread: [40, 10, 2]), 24, "only what is new")
        XCTAssertEqual(DownloadRules.kept(next: 3, before: 20, unread: [40, nil]), 0, "fewer fetches nothing")
        XCTAssertEqual(DownloadRules.kept(next: 5, before: 0, unread: []), 0)
    }
}
