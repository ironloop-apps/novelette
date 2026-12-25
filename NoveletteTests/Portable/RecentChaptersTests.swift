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
}
