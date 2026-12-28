import XCTest
@testable import Novelette
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ChapterCopiesTests: XCTestCase {
    /// Has one chapter, with a mark for its text.
    private final class Server: Transport, @unchecked Sendable {
        var title = "Chapter 2", text = "Two", etag = "\"2\""
        var offline = false
        var asked: [String] = []
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if offline { throw URLError(.notConnectedToInternet) }
            asked.append(request.url?.query ?? "")
            let same = request.value(forHTTPHeaderField: "If-None-Match") == etag
            let body = #"{"id":"c2","novelId":"n","title":"\#(title)","number":1,"contentParagraphs":["\#(text)"]}"#
            return (same ? Data() : Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: same ? 304 : 200, httpVersion: nil, headerFields: ["ETag": etag])!)
        }
    }

    private let server = Server()
    private var api: APIClient { APIClient(transport: server, credentials: Credentials(baseURL: "https://x.example.invalid", apiKey: "k")) }

    private func listed(_ title: String) -> ChapterSummary { ChapterSummary(id: "c2", novelId: "n", title: title, number: 2) }

    private func store(etag: String? = "\"2\"") -> OfflineStore {
        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.saveChapter(ChapterDetail(id: "c2", novelId: "n", title: "Chapter 2", number: 2, contentParagraphs: ["Two"], etag: etag))
        store.recordDownload(.init(chapterId: "c2", novelId: "n", novelTitle: "N", chapterTitle: "Chapter 2", number: 2))
        store.setPosition(.init(offset: 9, fraction: 0.5), chapter: "c2")
        return store
    }

    func testARenamedChapterKeepsItsPlace() async throws {
        let store = store()
        XCTAssertFalse(store.isOutdated(listed("Chapter 2")))
        XCTAssertTrue(store.isOutdated(listed("Chapter 2: The Map")))
        try await store.settleCopy(listed("Chapter 2: The Map"), using: api)
        XCTAssertEqual(server.asked, ["prefetch=0&record=0"])
        XCTAssertEqual(store.chapter("c2")?.title, "Chapter 2: The Map")
        XCTAssertEqual(store.chapter("c2")?.contentParagraphs, ["Two"])
        XCTAssertEqual(store.position(chapter: "c2")?.offset, 9)
        XCTAssertFalse(store.isOutdated(listed("Chapter 2: The Map")))
        XCTAssertEqual(store.downloadIndex()["c2"]?.novelTitle, "N")
    }

    func testAnotherChapterReplacesTheCopyAndItsPlace() async throws {
        let store = store()
        server.title = "Chapter 1"; server.text = "One"; server.etag = "\"1\""
        try await store.settleCopy(listed("Chapter 1"), using: api)
        XCTAssertEqual(store.chapter("c2")?.title, "Chapter 1")
        XCTAssertEqual(store.chapter("c2")?.contentParagraphs, ["One"])
        XCTAssertEqual(store.chapter("c2")?.etag, "\"1\"")
        XCTAssertNil(store.position(chapter: "c2"))
        XCTAssertFalse(store.isOutdated(listed("Chapter 1")))
    }

    func testACopyWithoutAMarkIsToldByItsText() async throws {
        let store = store(etag: nil)
        server.title = "Chapter 2: The Map"
        try await store.settleCopy(listed("Chapter 2: The Map"), using: api)
        XCTAssertEqual(store.chapter("c2")?.etag, "\"2\"")
        XCTAssertEqual(store.position(chapter: "c2")?.offset, 9)
        // A server that has yet another title for it isn't asked over and over.
        XCTAssertTrue(store.isOutdated(listed("Two")))
        try await store.settleCopy(listed("Two"), using: api)
        XCTAssertFalse(store.isOutdated(listed("Two")))
    }

    func testOfflineTheCopyStaysAsItIs() async {
        let store = store()
        server.offline = true
        do { try await store.settleCopy(listed("Chapter 1"), using: api); XCTFail("no answer") } catch {}
        XCTAssertEqual(store.chapter("c2")?.title, "Chapter 2")
        XCTAssertEqual(store.position(chapter: "c2")?.offset, 9)
        XCTAssertTrue(store.isOutdated(listed("Chapter 1")), "asked again")
    }

    func testAPlaceIsOnlyForItsOwnChapter() {
        let chapter = ChapterDetail(id: "c2", novelId: "n", title: "Chapter 1", number: 1, etag: "a")
        func place(_ title: String?, _ etag: String?) -> Bool { OfflineStore.Position(offset: 1, fraction: 0.1, title: title, etag: etag).isIn(chapter) }
        XCTAssertTrue(place("Chapter 1", "b"), "a corrected text is still the chapter")
        XCTAssertTrue(place("Chapter One", "a"), "renamed")
        XCTAssertTrue(place(nil, nil), "saved by an earlier version")
        XCTAssertFalse(place("Chapter 2", "b"))
        XCTAssertFalse(place("Chapter 2", nil))
    }

    func testCopiesAndPlacesFollowTheirChapterOnAShift() {
        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.saveChapter(ChapterDetail(id: "c1", novelId: "n", title: "Chapter 1", number: 1, contentParagraphs: ["One"],
                                        nextChapter: .init(id: "c2", title: "Chapter 2", number: 2)))
        store.recordDownload(.init(chapterId: "c1", novelId: "n", novelTitle: "N", chapterTitle: "Chapter 1", number: 1))
        store.setPosition(.init(offset: 10, fraction: 0.2, title: "Chapter 1", etag: "\"1\""), chapter: "c1")

        store.saveChapter(ChapterDetail(id: "c2", novelId: "n", title: "Chapter 2", number: 2, contentParagraphs: ["Two"],
                                        previousChapter: .init(id: "c1", title: "Chapter 1", number: 1)))
        store.recordDownload(.init(chapterId: "c2", novelId: "n", novelTitle: "N", chapterTitle: "Chapter 2", number: 2))
        store.setPosition(.init(offset: 20, fraction: 0.4, title: "Chapter 2", etag: "\"2\""), chapter: "c2")

        store.setPosition(.init(offset: 30, fraction: 0.6, title: "Chapter 3", etag: "\"3\""), chapter: "c3")

        let oldList = [
            ChapterSummary(id: "c1", novelId: "n", title: "Chapter 1", number: 1),
            ChapterSummary(id: "c2", novelId: "n", title: "Chapter 2", number: 2),
            ChapterSummary(id: "c3", novelId: "n", title: "Chapter 3", number: 3),
        ]
        let newList = [
            ChapterSummary(id: "c1", novelId: "n", title: "Prologue", number: 0),
            ChapterSummary(id: "c2", novelId: "n", title: "Chapter 1", number: 1),
            ChapterSummary(id: "c3", novelId: "n", title: "Chapter 2", number: 2),
            ChapterSummary(id: "c4", novelId: "n", title: "Chapter 3", number: 3),
        ]

        let moved = store.followChapters(of: "n", in: newList, previously: oldList)
        store.flush()

        XCTAssertEqual(moved.removed, ["c1"])
        XCTAssertEqual(moved.added, ["c3"])
        XCTAssertNil(store.chapter("c1"))
        XCTAssertEqual(store.chapter("c2")?.title, "Chapter 1")
        XCTAssertEqual(store.chapter("c2")?.contentParagraphs, ["One"])
        XCTAssertEqual(store.chapter("c2")?.nextChapter?.id, "c3")
        XCTAssertEqual(store.chapter("c3")?.title, "Chapter 2")
        XCTAssertEqual(store.chapter("c3")?.contentParagraphs, ["Two"])
        XCTAssertEqual(store.chapter("c3")?.previousChapter?.id, "c2")
        XCTAssertEqual(store.chapter("c3")?.nextChapter?.id, "c4")
        XCTAssertNil(store.downloadIndex()["c1"])
        XCTAssertEqual(store.downloadIndex()["c2"]?.chapterTitle, "Chapter 1")
        XCTAssertEqual(store.downloadIndex()["c3"]?.chapterTitle, "Chapter 2")
        XCTAssertFalse(store.isOutdated(newList[1]))
        XCTAssertFalse(store.isOutdated(newList[2]))
        XCTAssertNil(store.position(chapter: "c1"))
        XCTAssertEqual(store.position(chapter: "c2")?.offset, 10)
        XCTAssertEqual(store.position(chapter: "c3")?.offset, 20)
        XCTAssertEqual(store.position(chapter: "c4")?.offset, 30)
    }

    func testPreBuildPlaceWithoutTitleFollowsOrIsDroppedAfterShift() {
        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.setPosition(.init(offset: 11, fraction: 0.2), chapter: "c1")
        store.setPosition(.init(offset: 33, fraction: 0.5), chapter: "c3")
        let oldList = [
            ChapterSummary(id: "c1", novelId: "n", title: "Chapter 1", number: 1),
            ChapterSummary(id: "c2", novelId: "n", title: "Chapter 2", number: 2),
            ChapterSummary(id: "c3", novelId: "n", title: "Removed", number: 3),
        ]
        let newList = [
            ChapterSummary(id: "c1", novelId: "n", title: "Prologue", number: 0),
            ChapterSummary(id: "c2", novelId: "n", title: "Chapter 1", number: 1),
            ChapterSummary(id: "c3", novelId: "n", title: "Chapter 2", number: 2),
        ]

        store.followChapters(of: "n", in: newList, previously: oldList)
        store.flush()

        XCTAssertNil(store.position(chapter: "c1"))
        XCTAssertEqual(store.position(chapter: "c2")?.offset, 11)
        XCTAssertEqual(store.position(chapter: "c2")?.title, "Chapter 1")
        XCTAssertNil(store.position(chapter: "c3"), "not kept for another chapter after shift")
    }

    func testSavedPositionsAreListedOnce() {
        let store = store()
        store.setPosition(.init(offset: 1, fraction: 0.1), chapter: "c9")
        XCTAssertEqual(store.savedPositionIDs(), ["c2", "c9"], "the ones just written too")
    }
}
