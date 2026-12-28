import XCTest
@testable import Novelette

final class DownloadIndexTests: XCTestCase {
    private func chapter(_ n: Int) -> ChapterDetail { ChapterDetail(id: "c\(n)", novelId: "n", title: "Chapter \(n)", number: Double(n)) }
    private func entry(_ n: Int) -> OfflineStore.DownloadEntry {
        .init(chapterId: "c\(n)", novelId: "n", novelTitle: "Novel", chapterTitle: "Chapter \(n)", number: Double(n))
    }

    func testTheIndexIsKeptAndADownloadItMissedIsFound() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = OfflineStore(root: root)
        for n in 1...3 { store.saveChapter(chapter(n)); store.recordDownload(entry(n)) }
        store.flush()
        XCTAssertEqual(OfflineStore(root: root).downloadIndex(), store.downloadIndex())
        // Stopped before the index was written again.
        store.saveChapter(chapter(4))
        store.flush()
        let again = OfflineStore(root: root).downloadIndex()
        XCTAssertEqual(again.count, 4)
        XCTAssertEqual(again["c4"]?.novelId, "n")
        XCTAssertEqual(again["c1"]?.novelTitle, "Novel")
    }

    func testDeletingStaysDeleted() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = OfflineStore(root: root)
        for n in 1...3 { store.saveChapter(chapter(n)); store.recordDownload(entry(n)) }
        store.deleteChapter("c2")
        store.flush()
        XCTAssertEqual(Set(OfflineStore(root: root).downloadIndex().keys), ["c1", "c3"])
        store.wipe()
        store.flush()
        XCTAssertTrue(OfflineStore(root: root).downloadIndex().isEmpty)
    }

    func testASaveThatCouldNotBeWrittenSaysSo() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = OfflineStore(root: root)
        let first = await store.trySaveChapter(chapter(1))
        XCTAssertTrue(first)
        XCTAssertEqual(store.chapter("c1")?.title, "Chapter 1")
        // Where the write has nowhere to go, as on a disk that refuses it.
        try? FileManager.default.removeItem(at: root.appendingPathComponent("chapters"))
        let second = await store.trySaveChapter(chapter(2))
        XCTAssertFalse(second)
        XCTAssertFalse(store.hasChapter("c2"))
    }
}
