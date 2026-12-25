import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Novelette

final class LegacySettingsTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/")
    private var support: URL { root.appendingPathComponent("Support") }
    private var documents: URL { root.appendingPathComponent("Documents") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ manifest: String, in folder: URL, files: [String: String] = [:]) throws {
        let store = folder.appendingPathComponent("RCTAsyncLocalStorage_V1")
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: store.appendingPathComponent("manifest.json"))
        for (name, text) in files { try Data(text.utf8).write(to: store.appendingPathComponent(name)) }
    }

    private func read() -> LegacySettings.Store { LegacySettings.store(applicationSupport: support, documents: documents) }

    func testReadsTheOldStore() throws {
        XCTAssertEqual(read(), .missing)
        try write(#"{"@lock/v1/enabled":"0"}"#, in: documents)
        XCTAssertEqual(read(), .found(["@lock/v1/enabled": "0"]), "where older versions kept it")
        // Values too long for the list are files of their own.
        let app = support.appendingPathComponent("com.example.app")
        try write(#"{"@lock/v1/enabled":"1","@other":null,"@webnovel-reader/preferences/v1":null}"#, in: app)
        XCTAssertEqual(read(), .unreadable, "never taken for settings that were not there")
        try write(#"{"@lock/v1/enabled":"1","@webnovel-reader/preferences/v1":null}"#, in: app,
                  files: ["3209f77059de069fc6e126efa3081906": #"{"theme":"sepia"}"#])
        XCTAssertEqual(read(), .found(["@lock/v1/enabled": "1", "@webnovel-reader/preferences/v1": #"{"theme":"sepia"}"#]))
        try write("{", in: app)
        XCTAssertEqual(read(), .unreadable)
    }

    private let locked = LegacySettings.Store.found(["@lock/v1/enabled": "1", "@lock/v1/grace": "300",
                                                     "@webnovel-reader/preferences/v1": #"{"theme":"sepia"}"#])

    private func plan(_ store: LegacySettings.Store, _ step: LegacySettings.Step?, lockChosen: Bool = false, readerChosen: Bool = false) -> LegacySettings.Plan {
        LegacySettings.plan(store, step: step, lockChosen: lockChosen, readerChosen: readerChosen)
    }

    func testAnUpdateFromTheOldAppStaysLocked() {
        let taken = plan(locked, .first)
        XCTAssertEqual(taken.lock, 300)
        XCTAssertEqual(taken.reader?.theme, .sepia)
        XCTAssertEqual(taken.next, .done)
        XCTAssertEqual(plan(.found([:]), .first), .init(next: .done), "it wasn't locked, so there is nothing to ask")
        XCTAssertEqual(plan(.unreadable, .first), .init(next: .first), "tried again")
        XCTAssertEqual(plan(.missing, .first), .init(next: .ask))
    }

    func testChoicesMadeInThisAppStand() {
        XCTAssertEqual(plan(locked, .first, lockChosen: true, readerChosen: true), .init(next: .done))
        XCTAssertNil(plan(locked, .first, lockChosen: true).lock)
        // In use before this was added: nothing changes by itself, and only a lost lock is asked about.
        XCTAssertEqual(plan(locked, nil), .init(next: .ask))
        XCTAssertEqual(plan(locked, nil, lockChosen: true), .init(next: .done))
        XCTAssertEqual(plan(.found(["@lock/v1/enabled": "0"]), nil), .init(next: .done))
        XCTAssertEqual(plan(.unreadable, nil), .init(next: .later))
        XCTAssertEqual(plan(locked, .later), .init(next: .ask))
        // A new install was never the old app.
        XCTAssertEqual(plan(.missing, nil), .init(next: .done))
        XCTAssertEqual(plan(locked, .done), .init(next: .done))
        XCTAssertEqual(plan(locked, .ask, lockChosen: true), .init(next: .done))
        // An old store that stays unreadable when unlocked asks once instead of never.
        XCTAssertEqual(plan(.missing, .later), .init(next: .ask))
        XCTAssertEqual(plan(.missing, .later, lockChosen: true), .init(next: .done))
    }

    func testGrace() {
        XCTAssertEqual(["0", "60", "900", "77", "x"].map { LegacySettings.grace($0) }, [0, 60, 900, 60, 60])
        XCTAssertEqual(LegacySettings.grace(nil), 60)
    }

    func testReaderSettings() throws {
        let old = #"""
        {"fontFamily":"sans","fontSize":40,"lineHeight":1.8,"margin":30,"theme":"dark","themeColors":{"dark":{"background":"#101010","text":"red"},"x":{"text":"#000000"}},
         "paragraphSpacing":"relaxed","textAlign":"left","autoHideDelay":5000,"swipeNavigation":false,"readerMode":"scroll","readingDirection":"rtl",
         "tapZonePreset":"kindle","pageBreakMode":"keep-sentences","animatePagedTurns":false,"pagedSpread":false,"spreadCoverAlone":true,
         "scrollProgress":"hidden","progressReadout":"chapterTime","showPageNumber":true}
        """#
        let new = try XCTUnwrap(LegacySettings.reader(Data(old.utf8)))
        var expected = ReaderSettings()
        expected.font = .system; expected.fontSize = 30; expected.lineSpacing = 1.8; expected.margin = 30; expected.theme = .dark
        expected.themeColors = ["dark": .init(background: "#101010", text: nil)]
        expected.paragraphSpacing = 1.18; expected.justify = false; expected.autoHide = 5; expected.swipe = false; expected.mode = .scroll
        expected.rightToLeft = true; expected.tapZones = .kindle; expected.pageBreak = .keepSentences
        expected.scrollProgress = false; expected.readout = .chapterTime
        XCTAssertEqual(new, expected)
        XCTAssertNil(LegacySettings.reader(Data("x".utf8)))
        XCTAssertEqual(LegacySettings.reader(Data("{}".utf8)), ReaderSettings())
    }
}

final class BookContentPagesTests: XCTestCase {
    /// A book of `total` sections, answered late for the earlier ones.
    private final class Shelf: Transport, @unchecked Sendable {
        let total: Int, short: Int?
        private let lock = NSLock()
        private(set) var asked: [Int] = []
        private var inFlight = 0
        private(set) var peakInFlight = 0
        init(total: Int, short: Int? = nil) { self.total = total; self.short = short }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let start = Int(query.first { $0.name == "start" }?.value ?? "") ?? 0
            lock.withLock {
                asked.append(start)
                inFlight += 1
                peakInFlight = max(peakInFlight, inFlight)
            }
            defer { lock.withLock { inFlight -= 1 } }
            try await Task.sleep(nanoseconds: UInt64(max(10, 100 - start)) * 300_000)
            let count = min(start == short ? 5 : 32, total - start)
            let items = (start..<start + count).map {
                ["position": $0, "linear": true, "readable": true, "resource": ["id": "r\($0)", "href": "\($0).xhtml", "mediaType": "x"] as [String: Any]] as [String: Any]
            }
            let body: [String: Any] = ["publicationId": "b", "revisionId": "v", "start": start, "items": items, "total": total]
            return (try JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func sections(_ shelf: Shelf) async throws -> [String] {
        let api = APIClient(transport: shelf, credentials: Credentials(baseURL: "https://x.example.invalid", apiKey: "k"))
        return (try await api.allPublicationContent("b").items ?? []).map(\.resource.id)
    }

    func testAWholeBookInOrder() async throws {
        for total in [1, 32, 33, 100] {
            let shelf = Shelf(total: total)
            let found = try await sections(shelf)
            XCTAssertEqual(found, (0..<total).map { "r\($0)" })
            XCTAssertEqual(shelf.asked.count, (total + 31) / 32)
        }
        let found = try await sections(Shelf(total: 100, short: 32))
        XCTAssertEqual(found, (0..<100).map { "r\($0)" }, "a short page leaves no gap")
        let long = Shelf(total: 320)
        let longFound = try await sections(long)
        XCTAssertEqual(longFound, (0..<320).map { "r\($0)" })
        XCTAssertLessThanOrEqual(long.peakInFlight, 4)
    }
}
