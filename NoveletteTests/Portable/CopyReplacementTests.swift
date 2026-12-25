import XCTest
@testable import Novelette

final class CopyReplacementTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private lazy var store = OfflineStore(root: root)

    private func entry(_ id: String, _ title: String, _ number: Double) -> OfflineStore.DownloadEntry {
        .init(chapterId: id, novelId: "old", novelTitle: "", chapterTitle: title, number: number)
    }
    private func listed(_ id: String, _ title: String, _ number: Double) -> ChapterSummary {
        ChapterSummary(id: id, novelId: "new", title: title, number: number)
    }
    private func arrive(_ id: String, novel: String, text: String = "Text", picture: String? = nil) {
        store.saveChapter(ChapterDetail(id: id, novelId: novel, title: id, number: 1, contentParagraphs: [text],
                                        contentBlocks: picture.map { [ChapterBlock(tag: "p", text: "", html: "<img src=\"\($0)\">")] }))
        store.recordDownload(.init(chapterId: id, novelId: novel, novelTitle: "", chapterTitle: id, number: 1))
    }

    func testPairsByTitleThenNumber() {
        // The new source counts its prologue: the numbers are one off, the titles are not.
        let new = [listed("n1", "Prologue", 1), listed("n2", "Smoke", 2), listed("n3", "Ash", 3), listed("n9", "Nine", 9)]
        XCTAssertEqual(CopyReplacement.pairs(old: [entry("o1", "Smoke", 1), entry("o2", "ash ", 2), entry("o9", "Chapter 9", 9)], new: new),
                       ["n2": "o1", "n3": "o2", "n9": "o9"])
        XCTAssertEqual(CopyReplacement.pairs(old: [entry("o1", "Other", 1)], new: [listed("a", "A", 1), listed("b", "B", 1)]), [:],
                       "two could be meant: the old one stays")
        XCTAssertEqual(CopyReplacement.pairs(old: [entry("o1", "Other", 1)], new: []), [:])
    }

    func testEachOldCopyStaysUntilItsNewOneIsHere() {
        arrive("o1", novel: "old"); arrive("o2", novel: "old")
        store.awaitCopies(["n1": "o1", "n2": "o2"])
        XCTAssertNil(store.replaceCopy(arrived: "n1"), "still on its way")
        XCTAssertNotNil(store.chapter("o1"))
        arrive("n1", novel: "new")
        XCTAssertEqual(store.replaceCopy(arrived: "n1")?.chapterId, "o1")
        store.flush()
        XCTAssertNil(store.chapter("o1"))
        // The second never comes, also not after a restart.
        let later = OfflineStore(root: root)
        XCTAssertEqual(later.awaitedCopies(), ["n2": "o2"])
        XCTAssertNil(later.replaceCopy(arrived: "n2"))
        XCTAssertNotNil(later.chapter("o2"), "it stays readable")
        XCTAssertNotNil(later.downloadIndex()["o2"])
        XCTAssertNil(later.replaceCopy(arrived: "other"), "an ordinary download touches nothing")
    }

    func testAnEmptyOrPicturelessCopyIsNotAnArrival() {
        arrive("o1", novel: "old"); arrive("o2", novel: "old")
        store.awaitCopies(["n1": "o1", "n2": "o2"])
        arrive("n1", novel: "new", text: " ")
        XCTAssertNil(store.replaceCopy(arrived: "n1"))
        let map = "https://x.example/map.png"
        arrive("n2", novel: "new", text: "", picture: map)
        XCTAssertNil(store.replaceCopy(arrived: "n2"))
        store.flush()
        XCTAssertNotNil(store.chapter("o1"))
        XCTAssertNotNil(store.chapter("o2"))
        store.savePicture(Data([1]), src: map, novel: "new")
        XCTAssertEqual(store.replaceCopy(arrived: "n2")?.chapterId, "o2")
    }
}
