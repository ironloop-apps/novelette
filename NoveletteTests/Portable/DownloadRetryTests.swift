import XCTest
@testable import Novelette

final class DownloadRetryTests: XCTestCase {
    func testWithoutAServerEverythingWaits() {
        for error in [APIError.network("offline"), .unauthorized, .notConfigured, .status(403)] {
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

    func testASlowChapterIsGivenUpInTheEnd() {
        XCTAssertTrue(APIError.timedOut.isOffline, "saved copies still show")
        XCTAssertEqual(DownloadRetry.after(APIError.timedOut, tried: DownloadRetry.tries), .later)
        XCTAssertEqual(DownloadRetry.after(APIError.timedOut, tried: DownloadRetry.timeoutTries), .giveUp)
    }

    func testAServerThatIsDownCostsNoTries() {
        for error in [APIError.timedOut, .status(502), .status(530)] {
            XCTAssertTrue(DownloadRetry.isUnclear(error))
            XCTAssertEqual(DownloadRetry.after(error, tried: 99, serverThere: false), .wait)
        }
        for error in [APIError.status(404), .status(429), .unauthorized, .network("offline")] { XCTAssertFalse(DownloadRetry.isUnclear(error)) }
        XCTAssertEqual(DownloadRetry.after(APIError.status(404), tried: 1, serverThere: false), .giveUp)
    }

    func testAPictureIsAskedForAgainButNotForGood() {
        for error in [APIError.timedOut, .status(502), .status(429)] {
            XCTAssertEqual(DownloadRetry.picture(error, tried: 1), .later)
            XCTAssertEqual(DownloadRetry.picture(error, tried: DownloadRetry.tries), .giveUp)
        }
        for error in [APIError.status(404), .status(403), .status(401)] {
            XCTAssertEqual(DownloadRetry.picture(error, tried: 1), .giveUp, "refused by where it comes from")
        }
        XCTAssertEqual(DownloadRetry.picture(APIError.network("offline"), tried: 9), .wait)
        for error in [APIError.timedOut, .status(502)] {
            XCTAssertEqual(DownloadRetry.picture(error, tried: 9, serverThere: false), .wait)
        }
    }

    func testWaitsGrowToFiveMinutes() {
        XCTAssertEqual(DownloadRetry.pause(waits: 0), 15)
        XCTAssertEqual(DownloadRetry.pause(waits: 2), 60)
        XCTAssertEqual(DownloadRetry.pause(waits: 50), 300)
    }
}
