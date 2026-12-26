import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Novelette

final class ChapterTroubleTests: XCTestCase {
    func testASlowSourceIsNotBeingOffline() {
        XCTAssertTrue(ChapterTrouble.reason(APIError.timedOut).contains("too long"))
        XCTAssertEqual(ChapterTrouble.reason(APIError.network("The Internet connection appears to be offline.")), ChapterTrouble.offline)
        XCTAssertFalse(APIError.timedOut.isUnreachable)
        XCTAssertTrue(APIError.network("x").isUnreachable)
        XCTAssertFalse(APIError.status(502).isUnreachable)
    }

    func testWhatTheServerSaysOfTheSource() {
        func said(_ text: String) -> String { ChapterTrouble.reason(APIError.explained(502, text)) }
        XCTAssertTrue(said("chapter upstream fetch: chapter is no longer listed at upstream").contains("no longer lists"))
        XCTAssertTrue(said("chapter upstream fetch: lanternhall sent an empty chapter").contains("empty chapter"))
        XCTAssertTrue(said("chapter upstream fetch: unexpected status 403 Forbidden").contains("keeping the server out"))
        XCTAssertTrue(said("chapter upstream fetch: flaresolverr: status \"error\" (http 500)").contains("keeping the server out"))
        XCTAssertTrue(said("chapter upstream fetch: Get \"https://x.invalid/1\": context deadline exceeded").contains("too long"))
        XCTAssertTrue(said("chapter upstream fetch: unexpected status 404").contains("isn't there"))
        XCTAssertFalse(said("chapter upstream fetch: bad page https://x.invalid/chapter-404-the-end").contains("isn't there"), "a number in an address")
        XCTAssertFalse(said("chapter upstream fetch: goquery: strange thing").contains("goquery"), "a log line isn't shown")
        XCTAssertTrue(ChapterTrouble.reason(APIError.status(404)).contains("doesn't know"))
        XCTAssertEqual(ChapterTrouble.reason(APIError.unauthorized), APIError.unauthorized.localizedDescription)
    }

    func testAMoveThatDidntWork() throws {
        let said = ChapterTrouble.move(APIError.explained(502, "chapter list of the new source: context deadline exceeded"))
        XCTAssertTrue(said.contains("The new source took too long"), said)
        XCTAssertTrue(said.contains("Nothing was changed"))
        XCTAssertTrue(ChapterTrouble.move(APIError.timedOut).contains("may still go through"), "the server sees it through")
        XCTAssertTrue(ChapterTrouble.move(APIError.status(524)).contains("may still go through"))
        XCTAssertFalse(ChapterTrouble.move(APIError.explained(500, "migrate membership: disk")).contains("Nothing was changed"))
        XCTAssertNil(MigrateResult(read: 4, matched: 4).loss)
        XCTAssertEqual(MigrateResult(read: 10, matched: 7).loss, "3 of the 10 chapters you've read weren't found on the new source.")
        XCTAssertNil(try JSONDecoder().decode(MigrateResult.self, from: Data(#"{"status":"ok","to":"x"}"#.utf8)).loss, "an older server")
    }

    private struct Refusing: Transport {
        let body: String
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 502, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testTheReaderHearsTheReasonAndADownloadTheCode() async {
        func client(_ body: String) -> APIClient {
            APIClient(transport: Refusing(body: body), credentials: Credentials(baseURL: "https://x.invalid", apiKey: "k"))
        }
        let api = client(#"{"error":"chapter upstream fetch: x sent an empty chapter"}"#)
        do { _ = try await api.chapter("c", patient: true, explain: true); XCTFail("it was refused") } catch {
            XCTAssertEqual(error as? APIError, .explained(502, "chapter upstream fetch: x sent an empty chapter"))
        }
        do { _ = try await api.chapter("c"); XCTFail("it was refused") } catch { XCTAssertEqual(error as? APIError, .status(502)) }
        do { _ = try await client("<html>Bad gateway</html>").chapter("c", explain: true); XCTFail("it was refused") } catch {
            XCTAssertEqual(error as? APIError, .status(502), "a tunnel's own page says nothing")
        }
    }

    private struct Failing: Transport {
        let code: URLError.Code
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(code) }
    }

    /// Without a connection a chapter's pictures wait; as any other error, they counted as not to be had.
    func testAPictureWithoutAConnectionIsNotLost() async throws {
        func ask(_ code: URLError.Code) async -> Error? {
            let api = APIClient(transport: Failing(code: code), credentials: Credentials(baseURL: "https://x.invalid", apiKey: "k"))
            do { _ = try await api.imageData(try XCTUnwrap(api.coverRequest(for: "https://x.invalid/a.png"))); return nil } catch { return error }
        }
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .cannotFindHost] {
            let error = await ask(code)
            XCTAssertEqual((error as? APIError)?.isUnreachable, true, "\(code)")
        }
        let slow = await ask(.timedOut)
        XCTAssertEqual(slow as? APIError, .timedOut)
        let stopped = await ask(.cancelled)
        XCTAssertTrue(stopped is CancellationError)
    }
}
