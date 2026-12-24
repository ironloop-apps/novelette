import XCTest
@testable import Novelette
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class OpenedChapterTests: XCTestCase {
    /// Answers a chapter with its mark, and 304 to a client that holds it.
    private final class Marked: Transport, @unchecked Sendable {
        var sent = 0
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let same = request.value(forHTTPHeaderField: "If-None-Match") == "\"a\""
            if !same { sent += 1 }
            let body = #"{"id":"c1","novelId":"n","title":"One","number":1,"contentParagraphs":["Text"]}"#
            return (same ? Data() : Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: same ? 304 : 200, httpVersion: nil, headerFields: ["ETag": "\"a\""])!)
        }
    }

    func testAChapterHeldIsNotSentAgain() async throws {
        let transport = Marked()
        let api = APIClient(transport: transport, credentials: Credentials(baseURL: "https://x.example.invalid", apiKey: "k"))
        let chapter = try await api.chapter("c1")
        XCTAssertEqual(chapter.etag, "\"a\"")
        let again = try await api.openedChapter("c1", etag: chapter.etag)
        XCTAssertNil(again)
        XCTAssertEqual(transport.sent, 1)
        let other = try await api.openedChapter("c1", etag: "\"old\"")
        XCTAssertEqual(other?.title, "One")
        let kept = try JSONDecoder().decode(ChapterDetail.self, from: JSONEncoder().encode(chapter))
        XCTAssertEqual(kept.etag, chapter.etag, "kept with a download")
    }
}
