import XCTest
@testable import Novelette
import SQLite3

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

final class PaginationTests: XCTestCase {
    private func sampleText(size: Double = 19) -> NSAttributedString {
        let detail = try! JSONDecoder().decode(ChapterDetail.self, from: JSONSerialization.data(withJSONObject: Sample.chapterJSON("n-ember-c2")))
        var settings = ReaderSettings()
        settings.fontSize = size
        let renderer = ChapterRenderer(settings: settings, palette: .resolve(.light, systemDark: false), contentWidth: 330)
        return renderer.render(title: detail.title, blocks: ChapterContent.blocks(for: detail))
    }

    func testPagesCoverAllTextContiguously() {
        let text = sampleText()
        let layout = ChapterLayout(chapterId: "c", text: text, pageSize: CGSize(width: 330, height: 560))
        XCTAssertGreaterThan(layout.pageCount, 3)
        var expected = 0
        for range in layout.characterRanges {
            XCTAssertEqual(range.location, expected, "pages must not skip or repeat text")
            XCTAssertGreaterThan(range.length, 0)
            expected = NSMaxRange(range)
        }
        XCTAssertEqual(expected, text.length)
    }

    func testPageLookupAndRelayoutKeepsPlace() {
        let small = ChapterLayout(chapterId: "c", text: sampleText(), pageSize: CGSize(width: 330, height: 560))
        let page = small.pageCount / 2
        let offset = small.startOffset(ofPage: page)
        XCTAssertEqual(small.page(containing: offset), page)
        XCTAssertEqual(small.page(containing: offset + 1), page)
        XCTAssertEqual(small.page(containing: Int.max), small.pageCount - 1)

        let big = ChapterLayout(chapterId: "c", text: sampleText(size: 26), pageSize: CGSize(width: 330, height: 560))
        XCTAssertGreaterThan(big.pageCount, small.pageCount)
        let after = big.page(containing: offset)
        XCTAssertTrue(big.characterRanges[after].location <= offset && offset < NSMaxRange(big.characterRanges[after]))
    }

    func testEmptyChapterHasOnePage() {
        let layout = ChapterLayout(chapterId: "c", text: NSAttributedString(string: ""), pageSize: CGSize(width: 300, height: 500))
        XCTAssertEqual(layout.pageCount, 1)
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
        let api = APIClient(transport: SampleTransport(), credentials: Credentials(baseURL: "https://x.example.invalid", apiKey: "k"))
        let url = try api.makeURL("/api/v1/search", query: ["q": "a+b c"])
        XCTAssertEqual(url.query, "q=a%2Bb%20c")
    }
}

/// Fails every request until `online` is set.
final class FlakyTransport: Transport, @unchecked Sendable {
    var online = false
    var calls: [String] = []
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        calls.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
        guard online else { throw URLError(.notConnectedToInternet) }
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

final class DictionaryTests: XCTestCase {
    func testMorphyCandidates() {
        XCTAssertEqual(Morphy.normalise("  “Burning,” "), "burning")
        XCTAssertEqual(Morphy.normalise("lamplighter’s"), "lamplighter")
        let forms = Morphy.allCandidates("burning")
        XCTAssertEqual(forms.first, "burning")
        XCTAssertTrue(forms.contains("burn"))
        XCTAssertEqual(Morphy.candidates("cities", pos: "noun").first, "city", "longest suffix first")
        XCTAssertFalse(Morphy.candidates("is", pos: "verb").contains("i"), "one-letter stems are never words")
    }

    @MainActor
    func testLookupUsesLemmaExceptionsAndPronunciation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dict-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Sample.dictionaryFile().write(to: root.appendingPathComponent("sample-en.sqlite"))
        let store = DictionaryStore(root: root)
        XCTAssertEqual(store.installed.map(\.name), ["Sample English"])

        let burning = try XCTUnwrap(store.lookup("Burning"))
        XCTAssertEqual(burning.matched, "burn")
        XCTAssertEqual(burning.ipa, "ˈbɝnɪŋ", "IPA is for the word as read")
        XCTAssertEqual(burning.senses.first?.pos, "verb")
        XCTAssertEqual(burning.senses.first?.synonyms, ["blaze", "flame"])

        XCTAssertEqual(store.lookup("cities")?.matched, "city", "irregular forms come from the exceptions table")
        XCTAssertNil(store.lookup("zzzz"))
        XCTAssertNil(store.lookup("two words"))

        store.remove("sample-en")
        XCTAssertTrue(store.installed.isEmpty)
    }
}

final class WordbankTests: XCTestCase {
    func testExportFormats() {
        let word = WordbankEntry(kind: .word, word: "burning", lemma: "burn", sentence: "The ink\twas\nburning.",
                                 publicationTitle: "Notes", createdAt: Date())
        XCTAssertEqual(Wordbank.tsv([word]), "burning\t(burn) The ink was burning. — Notes")
        let quote = WordbankEntry(kind: .passage, word: " A quiet line ", sentence: "", publicationTitle: "Notes", createdAt: Date())
        XCTAssertEqual(Wordbank.quotes([quote]), "“A quiet line”\n— Notes")
    }

    func testLegacyImportReadsReactNativeTable() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-\(UUID().uuidString).db").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        sqlite3_exec(db, """
        CREATE TABLE wordbank_entries (id INTEGER PRIMARY KEY, kind TEXT, word TEXT, lemma TEXT, sentence TEXT, publication_id TEXT,
          publication_title TEXT, resource_id TEXT, progression REAL, quote_before TEXT, quote_highlight TEXT, quote_after TEXT, created_at INTEGER);
        INSERT INTO wordbank_entries (kind, word, lemma, sentence, publication_id, publication_title, resource_id, progression, created_at)
          VALUES ('word', 'alighted', 'alight', 'She alighted.', 'b-1', 'Notes', 'res-1', 0.25, 1700000000000),
                 ('passage', 'A whole line.', NULL, 'A whole line.', 'b-1', 'Notes', 'res-2', 0.5, 1700000100000);
        """, nil, nil, nil)
        sqlite3_close(db)
        let entries = try XCTUnwrap(Wordbank.legacyEntries(at: path))
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].kind, .passage, "newest first")
        XCTAssertEqual(entries[1].lemma, "alight")
        XCTAssertEqual(entries[1].progression, 0.25)
        XCTAssertEqual(entries[1].createdAt.timeIntervalSince1970, 1_700_000_000, accuracy: 0.001, "created_at is milliseconds")
    }
}

final class BookPackageTests: XCTestCase {
    func testAssetPathsAreFoundOnceWithoutQueries() {
        let html = #"<img src="/api/v1/publications/b-1/assets/r9"><p style="background:url('/api/v1/publications/b-1/assets/r10?x=1')">"#
            + #"<img src="/api/v1/publications/b-1/assets/r9">"#
        XCTAssertEqual(BookPackages.assetPaths(in: html, publication: "b-1"),
                       ["/api/v1/publications/b-1/assets/r9", "/api/v1/publications/b-1/assets/r10"])
    }

    func testJavaScriptStringsAreEscaped() {
        XCTAssertEqual(BookHTML.js("a\"b</script>"), #""a\"b<\/script>""#)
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

    func testSentencePageBreaksStayContiguousAndEndOnSentences() {
        let sentence = "The lamplighters came out at dusk, one street at a time, and the city slowly remembered its shape again. "
        // Paragraph spacing matters: the reader uses it, and it once pushed cut lines off the page.
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 14
        style.minimumLineHeight = 26
        style.maximumLineHeight = 26
        let text = NSAttributedString(string: (0..<30).map { _ in String(repeating: sentence, count: 3) }.joined(separator: "\n"),
                                      attributes: [.font: UIFont.systemFont(ofSize: 17), .paragraphStyle: style])
        let fill = ChapterLayout(chapterId: "c", text: text, pageSize: CGSize(width: 300, height: 400), pageBreak: .fill)
        let keep = ChapterLayout(chapterId: "c", text: text, pageSize: CGSize(width: 300, height: 400), pageBreak: .keepSentences)
        XCTAssertGreaterThanOrEqual(keep.pageCount, fill.pageCount)
        // A cut page may give up at most the bottom two thirds, never more than that.
        for i in 0..<(keep.pageCount - 1) {
            let used = keep.layoutManager.usedRect(for: keep.containers[i]).height
            XCTAssertGreaterThan(used, 400 * 0.3, "page \(i) is nearly empty")
        }
        var next = 0
        let string = text.string as NSString
        for (i, range) in keep.characterRanges.enumerated() {
            XCTAssertEqual(range.location, next, "page \(i) starts where the last ended")
            next = NSMaxRange(range)
            if i < keep.pageCount - 1 {
                let tail = string.substring(with: range).trimmingCharacters(in: .whitespaces)
                XCTAssertTrue(tail.hasSuffix(".") || tail.hasSuffix("\n"), "page \(i) should end on a sentence: …\(tail.suffix(20))")
            }
        }
        XCTAssertEqual(next, text.length)
    }
}
