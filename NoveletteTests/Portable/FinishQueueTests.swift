import XCTest
@testable import Novelette

final class FinishQueueTests: XCTestCase {
    func testAFinishedBookWaitsForTheServer() throws {
        var queue = FinishQueue()
        queue.want("a", true)
        let books = try JSONDecoder().decode([Publication].self, from: Data(#"[{"id":"a","title":"A","activeRevisionId":"r"},{"id":"b","title":"B","activeRevisionId":"r"}]"#.utf8))
        XCTAssertEqual(queue.applied(to: books).map(\.finished), [true, books[1].finished])
        queue.want("a", false)
        queue.sent("a", true)
        XCTAssertEqual(queue.wanted, ["a": false], "changed while the first was on its way")
        queue.sent("a", false)
        XCTAssertTrue(queue.isEmpty)
    }

    func testAnUndoneFinishStaysUndoneUntilSent() throws {
        let fresh = try JSONDecoder().decode(Publication.self, from: Data(#"{"id":"a","title":"A","activeRevisionId":"r","finished":true}"#.utf8))
        var queue = FinishQueue()
        XCTAssertEqual(queue.applied(to: fresh).finished, true)
        queue.want("a", false)
        XCTAssertEqual(queue.applied(to: fresh).finished, false, "the server hasn't heard yet")
    }

    func testOnlyARealNoIsFinal() {
        XCTAssertTrue(FinishQueue.isRefused(APIError.status(404)))
        for code in [401, 403, 429, 500, 503] { XCTAssertFalse(FinishQueue.isRefused(APIError.status(code)), "\(code)") }
        XCTAssertFalse(FinishQueue.isRefused(APIError.unauthorized))
        XCTAssertFalse(FinishQueue.isRefused(URLError(.timedOut)))
    }

    func testOnlyAServerOutOfReachIsWaitedFor() {
        XCTAssertTrue(FinishQueue.shouldWait(URLError(.notConnectedToInternet)))
        XCTAssertTrue(FinishQueue.shouldWait(APIError.status(503)))
        for code in [520, 522, 524, 530] { XCTAssertTrue(FinishQueue.shouldWait(APIError.status(code)), "Cloudflare \(code): the server is away") }
        XCTAssertFalse(FinishQueue.shouldWait(APIError.status(531)))
        XCTAssertFalse(FinishQueue.shouldWait(URLError(.cancelled)))
        XCTAssertFalse(FinishQueue.shouldWait(APIError.status(404)))
    }
}
