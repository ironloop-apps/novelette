import XCTest
@testable import Novelette
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Foundation-only tests: run by CI with the app, and on Linux with `swift test`.

final class InlineHTMLTests: XCTestCase {
    func testEmphasisAndBreaks() {
        let runs = InlineHTML.parse("A <em>quiet</em> and <strong>bold <em>both</em></strong><br/>line &amp; more")
        XCTAssertEqual(runs.map(\.text).joined(), "A quiet and bold both\u{2028}line & more")
        XCTAssertTrue(runs.contains { $0.text == "quiet" && $0.italic && !$0.bold })
        XCTAssertTrue(runs.contains { $0.text == "both" && $0.italic && $0.bold })
    }

    func testLiteralAsterisksStayProse() {
        let chapter = ChapterDetail(id: "c", novelId: "n", title: "T", number: 1,
                                    contentParagraphs: ["Iron*5 and *not emphasis*"],
                                    contentBlocks: [ChapterBlock(tag: "p", text: "Iron*5 and *not emphasis*", html: nil)])
        let blocks = ChapterContent.blocks(for: chapter)
        XCTAssertEqual(blocks.first?.runs, [InlineRun(text: "Iron*5 and *not emphasis*")])
    }

    func testEntities() {
        XCTAssertEqual(InlineHTML.decodeEntities("&#34;hi&#39; &hellip; &#x2014;"), "\"hi' … —")
        XCTAssertEqual(InlineHTML.decodeEntities("a & b"), "a & b")
    }
}

final class ChapterContentTests: XCTestCase {
    func testTagsImagesAndFences() {
        let paragraphs = ["Heading", "Body text", "", "```", "let x = 1", "```", "Quote"]
        let blocks = [
            ChapterBlock(tag: "h2", text: "Heading", html: nil),
            ChapterBlock(tag: "p", text: "Body text", html: "Body <em>text</em>"),
            ChapterBlock(tag: "p", text: "", html: "<img src=\"https://img.example.invalid/a.png\" alt=\"Map\">"),
            ChapterBlock(tag: "p", text: "```", html: nil),
            ChapterBlock(tag: "p", text: "let x = 1", html: nil),
            ChapterBlock(tag: "p", text: "```", html: nil),
            ChapterBlock(tag: "blockquote", text: "Quote", html: nil),
        ]
        let chapter = ChapterDetail(id: "c", novelId: "n", title: "T", number: 1, contentParagraphs: paragraphs, contentBlocks: blocks)
        let out = ChapterContent.blocks(for: chapter)
        XCTAssertEqual(out.count, 5)
        XCTAssertEqual(out[0].kind, .heading(2))
        XCTAssertEqual(out[2].kind, .image(src: "https://img.example.invalid/a.png", alt: "Map"))
        XCTAssertEqual(out[3].kind, .pre)
        XCTAssertEqual(out[3].runs.first?.text, "let x = 1")
        XCTAssertEqual(out[4].kind, .quote)
    }

    func testParagraphsOnlyAndBlocksOnly() {
        let a = ChapterDetail(id: "c", novelId: "n", title: "T", number: 1, contentParagraphs: ["One", "Two"], contentBlocks: nil)
        XCTAssertEqual(ChapterContent.blocks(for: a).count, 2)
        let b = ChapterDetail(id: "c", novelId: "n", title: "T", number: 1, contentParagraphs: nil,
                              contentBlocks: [ChapterBlock(tag: "p", text: "Only", html: nil)])
        XCTAssertEqual(ChapterContent.blocks(for: b).first?.runs.first?.text, "Only")
    }
}

final class ChapterImageTests: XCTestCase {
    private func chapter(_ blocks: [(String, String)]) -> ChapterDetail {
        ChapterDetail(id: "c", novelId: "n", title: "T", number: 1,
                      contentParagraphs: blocks.map(\.0),
                      contentBlocks: blocks.map { ChapterBlock(tag: "p", text: $0.0, html: $0.1) })
    }

    private func kinds(_ blocks: [ReaderBlock]) -> [String] {
        blocks.map {
            if case .image(let src, _) = $0.kind { return "img " + src }
            return $0.runs.map(\.text).joined()
        }
    }

    func testEveryImageInABlockIsShownInOrder() {
        let c = chapter([("", #"<img src="https://img.kfcok.net/a/1.webp"><br><img src="https://img.kfcok.net/a/2.webp" alt="Page 2">"#)])
        XCTAssertEqual(kinds(ChapterContent.blocks(for: c)), ["img https://img.kfcok.net/a/1.webp", "img https://img.kfcok.net/a/2.webp"])
    }

    func testTextAroundAnImageIsKept() {
        let c = chapter([("Before after", #"Before <img src="https://x.example/i.png"> after"#)])
        XCTAssertEqual(kinds(ChapterContent.blocks(for: c)), ["Before", "img https://x.example/i.png", "after"])
    }

    func testProtocolRelativeAndLazySources() {
        let c = chapter([("", #"<img data-src="//cdn.example/l.jpg" src="">"#), ("", #"<img src='//cdn.example/p.jpg'>"#)])
        XCTAssertEqual(kinds(ChapterContent.blocks(for: c)), ["img https://cdn.example/l.jpg", "img https://cdn.example/p.jpg"])
    }

    func testUnsafeSourcesAreDropped() {
        let c = chapter([("", #"<img src="data:image/png;base64,AAAA">"#), ("Text.", "Text.")])
        XCTAssertEqual(kinds(ChapterContent.blocks(for: c)), ["Text."])
    }
}

final class ModelTests: XCTestCase {
    func testNullArraysAndMissingFields() throws {
        let json = #"{"id":"c1","novelId":"n","title":"Ch","number":3,"contentParagraphs":null,"contentBlocks":null}"#
        let c = try JSONDecoder().decode(ChapterDetail.self, from: Data(json.utf8))
        XCTAssertNil(c.contentParagraphs)
        XCTAssertEqual(c.number.chapterLabel, "3")
        XCTAssertEqual(12.5.chapterLabel, "12.5")
    }

    func testCredentialNormalisation() {
        XCTAssertEqual(Credentials.normalise(" reader.example.invalid/api/v1/ "), "https://reader.example.invalid")
        XCTAssertEqual(Credentials.normalise("http://10.0.0.5:8080/"), "http://10.0.0.5:8080")
    }

    func testQueryEncodingKeepsPlus() throws {
        let api = APIClient(transport: FlakyTransport(), credentials: Credentials(baseURL: "https://x.example.invalid", apiKey: "k"))
        let url = try api.makeURL("/api/v1/search", query: ["q": "a+b c"])
        XCTAssertEqual(url.query, "q=a%2Bb%20c")
    }
}

/// Fails every request until `online` is set.
final class FlakyTransport: Transport, @unchecked Sendable {
    var online = false
    var failure = URLError(.notConnectedToInternet)
    var calls: [String] = []
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        calls.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
        guard online else { throw failure }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class OutboxTests: XCTestCase {
    func testQueuedReadMarksReplayInOrderOnceOnline() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = OfflineStore(root: dir)
        let transport = FlakyTransport()
        let api = APIClient(transport: transport, credentials: Credentials(baseURL: "https://x.example.invalid", apiKey: "k"))
        let outbox = ReadOutbox(store: store)
        outbox.enqueue(chapterId: "a", read: true)
        outbox.enqueue(chapterId: "b", read: true)
        outbox.enqueue(chapterId: "a", read: false) // latest intent wins
        await outbox.drain(using: api)
        XCTAssertEqual(outbox.pending.count, 2)

        store.flush()
        XCTAssertEqual(ReadOutbox(store: store).pending, outbox.pending, "queue must survive a relaunch")

        transport.online = true
        await outbox.drain(using: api)
        XCTAssertTrue(outbox.pending.isEmpty)
        XCTAssertEqual(transport.calls.suffix(2), ["POST /api/v1/admin/mark-read/chapter/b", "DELETE /api/v1/admin/mark-read/chapter/a"])
    }

    func testPositionsRoundTrip() {
        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.setPosition(.init(offset: 420, fraction: 0.3), chapter: "id/with:odd chars")
        XCTAssertEqual(store.position(chapter: "id/with:odd chars"), .init(offset: 420, fraction: 0.3))
    }
}

final class MorphyTests: XCTestCase {
    func testMorphyCandidates() {
        XCTAssertEqual(Morphy.normalise("  “Burning,” "), "burning")
        XCTAssertEqual(Morphy.normalise("lamplighter’s"), "lamplighter")
        let forms = Morphy.allCandidates("burning")
        XCTAssertEqual(forms.first, "burning")
        XCTAssertTrue(forms.contains("burn"))
        XCTAssertEqual(Morphy.candidates("cities", pos: "noun").first, "city", "longest suffix first")
        XCTAssertFalse(Morphy.candidates("is", pos: "verb").contains("i"), "one-letter stems are never words")
    }
}

final class ReaderPreferenceTests: XCTestCase {
    func testOldSettingsKeepTheirValuesAndGainDefaults() throws {
        let old = #"{"font":"atkinson","fontSize":23,"lineSpacing":1.4,"margin":30,"justify":false,"theme":"sepia","mode":"scroll","turn":"curl","tapToTurn":false,"markReadAtEnd":true,"keepAwake":false,"showProgress":true}"#
        let s = try JSONDecoder().decode(ReaderSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.font, .atkinson)
        XCTAssertEqual(s.fontSize, 23)
        XCTAssertEqual(s.turn, .curl)
        XCTAssertEqual(s.paragraphSpacing, 0.82, "new fields take their defaults")
        XCTAssertEqual(s.tapZones, .disabled, "edge taps turned off become no tap zones")
        let round = try JSONDecoder().decode(ReaderSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(round, s)
    }

    func testTapZonesMirrorForRightToLeft() {
        var s = ReaderSettings()
        s.tapZones = .leftRight
        XCTAssertEqual(TapZones.action(at: CGPoint(x: 0.1, y: 0.5), s), .previous)
        XCTAssertEqual(TapZones.action(at: CGPoint(x: 0.9, y: 0.5), s), .next)
        XCTAssertEqual(TapZones.action(at: CGPoint(x: 0.5, y: 0.5), s), .chrome)
        s.rightToLeft = true
        XCTAssertEqual(TapZones.action(at: CGPoint(x: 0.1, y: 0.5), s), .next)
        s.tapInversion = .horizontal
        XCTAssertEqual(TapZones.action(at: CGPoint(x: 0.1, y: 0.5), s), .previous, "inversion and RTL cancel out")
        s.tapZones = .edge
        s.rightToLeft = false
        s.tapInversion = .none
        XCTAssertEqual(TapZones.action(at: CGPoint(x: 0.05, y: 0.5), s), .next, "both edges advance")
        XCTAssertEqual(TapZones.action(at: CGPoint(x: 0.5, y: 0.9), s), .previous)
        s.tapZones = .disabled
        XCTAssertEqual(TapZones.action(at: CGPoint(x: 0.95, y: 0.5), s), .chrome)
    }

    func testWhatASettingChangesOnABooksPage() {
        func change(_ edit: (inout ReaderSettings) -> Void) -> ReaderSettings.BookChange {
            var new = ReaderSettings(); edit(&new)
            return ReaderSettings().bookChange(to: new)
        }
        XCTAssertEqual(change { $0.fontSize = 24 }, .init(text: true))
        XCTAssertEqual(change { $0.margin = 40; $0.font = .atkinson }, .init(text: true))
        XCTAssertEqual(change { $0.theme = .sepia }, .init(colours: true))
        XCTAssertEqual(change { $0.turn = .curl }, .init(page: true))
        XCTAssertEqual(change { $0.keepAwake = false; $0.autoHide = 0; $0.tapZones = .kindle; $0.readout = .percent }, .init(), "nothing on the page")
        var large = ReaderSettings(); large.fontSize = 34
        XCTAssertEqual(large.fontSize(stepped: 1), 34)
        XCTAssertEqual(large.fontSize(stepped: -1), 33)
    }
}
