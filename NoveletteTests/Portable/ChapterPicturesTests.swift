import XCTest
@testable import Novelette

final class ChapterPicturesTests: XCTestCase {
    private func chapter(_ id: String, _ pictures: String...) -> ChapterDetail {
        ChapterDetail(id: id, novelId: "n", title: id, number: 1, contentParagraphs: pictures.map { _ in "" },
                      contentBlocks: pictures.map { ChapterBlock(tag: "p", text: "", html: "<img src=\"\($0)\">") })
    }
    private func keep(_ c: ChapterDetail, in store: OfflineStore) {
        store.saveChapter(c)
        store.recordDownload(.init(chapterId: c.id, novelId: "n", novelTitle: "", chapterTitle: c.title, number: 1))
        for src in ChapterPictures.sources(of: c) { store.savePicture(Data(src.utf8), src: src, novel: "n") }
    }
    private func store() -> OfflineStore {
        OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    func testAPictureIsTheSameUnderANewSignature() {
        let a = "https://x.example/p.png?X-Amz-Date=1&X-Amz-Signature=aa", b = "https://x.example/p.png?X-Amz-Date=2&X-Amz-Signature=bb"
        XCTAssertEqual(ChapterPictures.file(a), ChapterPictures.file(b))
        XCTAssertNotEqual(ChapterPictures.file("https://x.example/p.png?v=1"), ChapterPictures.file("https://x.example/p.png?v=2"))
        XCTAssertEqual(ChapterPictures.sources(of: chapter("c", a, b, "https://x.example/q.png")).count, 2)
        // As it is on devices: another name would orphan every picture kept.
        XCTAssertEqual(ChapterPictures.file("a"), "af63dc4c8601ec8c")
    }

    func testPicturesGoWithTheLastChapterThatShowsThem() {
        let store = store()
        keep(chapter("a", "https://x.example/banner", "https://x.example/one"), in: store)
        keep(chapter("b", "https://x.example/banner", "https://x.example/two"), in: store)
        store.flush()
        XCTAssertEqual(store.picture("https://x.example/two", novel: "n"), Data("https://x.example/two".utf8))
        XCTAssertGreaterThan(store.downloadsSize(), 0)
        store.deleteChapter("a")
        store.prunePictures(novel: "n")
        store.flush()
        XCTAssertFalse(store.hasPicture("https://x.example/one", novel: "n"))
        XCTAssertTrue(store.hasPicture("https://x.example/banner", novel: "n"), "the other chapter shows it")
        store.deleteDownloads(novel: "n")
        store.flush()
        XCTAssertFalse(store.hasPicture("https://x.example/banner", novel: "n"))
        XCTAssertEqual(store.downloadsSize(), 0)
    }
}
