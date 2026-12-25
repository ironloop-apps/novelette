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
}
