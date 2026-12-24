import XCTest
@testable import Novelette

final class LegacySignInTests: XCTestCase {
    func testReadsTheOldAppsSignIn() {
        let old = LegacySignIn.decode(Data(#"{"version":2,"baseUrl":"https://books.example.com","apiKey":"k"}"#.utf8))
        XCTAssertEqual(old?.baseURL, "https://books.example.com")
        XCTAssertEqual(old?.apiKey, "k")
        for bad in [#"{"version":2,"baseUrl":null,"apiKey":null}"#, #"{"version":2,"baseUrl":"https://a.example","apiKey":""}"#, "x"] {
            XCTAssertNil(LegacySignIn.decode(Data(bad.utf8)), bad)
        }
    }

    func testRemovesOnlyTheOldAppsCopies() throws {
        let docs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for name in LegacySignIn.leftovers + ["SQLite", "dictionaries-v1"] {
            try FileManager.default.createDirectory(at: docs.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        LegacySignIn.removeLeftovers(in: docs)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: docs.path).sorted(), ["SQLite", "dictionaries-v1"])
        try FileManager.default.removeItem(at: docs)
    }
}
