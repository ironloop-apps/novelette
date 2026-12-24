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

    func testOnlyAServerOutOfReachIsWaitedFor() {
        XCTAssertTrue(FinishQueue.shouldWait(URLError(.notConnectedToInternet)))
        XCTAssertTrue(FinishQueue.shouldWait(APIError.status(503)))
        XCTAssertFalse(FinishQueue.shouldWait(URLError(.cancelled)))
        XCTAssertFalse(FinishQueue.shouldWait(APIError.status(404)))
    }
}
