import XCTest
@testable import Novelette

final class DownloadRetryTests: XCTestCase {
    func testWithoutAServerEverythingWaits() {
        for error in [APIError.network("offline"), .unauthorized, .notConfigured] {
            XCTAssertEqual(DownloadRetry.after(error, tried: 9), .wait)
        }
    }

    func testAStumbleIsTriedAgainAndARefusalIsNot() {
        XCTAssertEqual(DownloadRetry.after(APIError.status(502), tried: 1), .later)
        XCTAssertEqual(DownloadRetry.after(APIError.status(429), tried: 2), .later)
        XCTAssertEqual(DownloadRetry.after(APIError.status(502), tried: DownloadRetry.tries), .giveUp)
        XCTAssertEqual(DownloadRetry.after(APIError.status(404), tried: 1), .giveUp)
        XCTAssertEqual(DownloadRetry.after(APIError.decode("odd"), tried: 1), .giveUp)
    }

    func testWaitsGrowToFiveMinutes() {
        XCTAssertEqual(DownloadRetry.pause(waits: 0), 15)
        XCTAssertEqual(DownloadRetry.pause(waits: 2), 60)
        XCTAssertEqual(DownloadRetry.pause(waits: 50), 300)
    }
}
