import XCTest
@testable import Novelette

final class RecentChaptersTests: XCTestCase {
    private let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    private func chapter(_ id: String, _ title: String = "One") -> ChapterDetail {
        ChapterDetail(id: id, novelId: "n", title: title, number: 1, contentParagraphs: ["Text"], etag: "e")
    }

    func testAChapterReadLatelyIsThereButIsNoDownload() {
        store.keepRecent(chapter("a"))
        XCTAssertEqual(store.recent("a", listed: "One"), chapter("a"))
        XCTAssertEqual(store.recent("a", listed: nil), chapter("a"), "no list to say otherwise")
        XCTAssertNil(store.recent("a", listed: "Prologue"), "the id is another chapter's by now")
        XCTAssertNil(store.recent("b", listed: nil))
        XCTAssertTrue(store.hasRecent("a"))
        XCTAssertFalse(store.hasChapter("a"))
        XCTAssertTrue(store.downloadedChapterIDs().isEmpty)
    }

    func testTheOldestGiveWay() {
        store.keepRecent(chapter("old"))
        store.flush()
        let dir = store.root.appendingPathComponent("recent")
        for file in try! FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -9999)], ofItemAtPath: file.path)
        }
        for i in 0..<OfflineStore.recentLimit { store.keepRecent(chapter("c\(i)")) }
        store.flush()
        XCTAssertFalse(store.hasRecent("old"))
        XCTAssertTrue(store.hasRecent("c0"))
        XCTAssertGreaterThan(store.readingCacheSize(), 0)
        store.clearReadingCache()
        XCTAssertFalse(store.hasRecent("c0"), "cleared with the reading cache")
    }

    func testWhichOfTheListOpenOffline() {
        store.keepRecent(chapter("a"))
        store.keepRecent(chapter("b", "Two"))
        store.flush()
        let list = ["a": "One", "b": "Another by now", "c": "Three"].map { ChapterSummary(id: $0.key, novelId: "n", title: $0.value, number: 1) }
        XCTAssertEqual(store.recentOnes(in: list), ["a"], "not under a title that is another chapter's")
        XCTAssertEqual(store.recentOnes(in: []), [])
    }

    /// The way past a missing chapter leads only to one that opens.
    func testOpensOffline() {
        store.keepRecent(chapter("a"))
        store.flush()
        XCTAssertTrue(store.opensOffline("a", listed: "One"))
        XCTAssertFalse(store.opensOffline("a", listed: "Prologue"), "its file is there, but it is another chapter's")
        XCTAssertFalse(store.opensOffline("b", listed: "Two"))
    }

    func testTheNearestChapterOnThisDevice() {
        let list = (1...9).map { ChapterSummary(id: "c\($0)", novelId: "n", title: "\($0)", number: Double($0)) }.shuffled()
        let held: Set<String> = ["c2", "c3", "c7", "c9"]
        func next(_ id: String, _ forward: Bool) -> String? { ReadMarks.nearest(to: id, forward: forward, in: list) { held.contains($0) }?.id }
        XCTAssertEqual(next("c4", true), "c7", "past the missing ones")
        XCTAssertEqual(next("c6", false), "c3")
        XCTAssertNil(next("c9", true))
        XCTAssertNil(next("c2", false))
        XCTAssertNil(next("x", true), "not in the list")
    }
}
