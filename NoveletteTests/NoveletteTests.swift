import JavaScriptCore
import XCTest
@testable import Novelette
import SQLite3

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

    /// Lays the text out as a page does, and gives each character's place and line.
    private func places(_ paragraphs: [String], size: Double, width: CGFloat, justify: Bool, spacing: Double = 0) -> (text: NSString, x: [CGFloat], line: [CGFloat]) {
        var settings = ReaderSettings()
        settings.fontSize = size
        settings.justify = justify
        settings.letterSpacing = spacing
        let renderer = ChapterRenderer(settings: settings, palette: .resolve(.light, systemDark: false), contentWidth: width)
        let detail = ChapterDetail(id: "c", novelId: "n", title: "T", number: 1, contentParagraphs: paragraphs)
        let layout = ChapterLayout(chapterId: "c", text: renderer.render(title: "T", blocks: ChapterContent.blocks(for: detail)),
                                   pageSize: CGSize(width: width, height: 20_000))
        var x: [CGFloat] = [], line: [CGFloat] = []
        for i in 0..<layout.length {
            let glyph = layout.layoutManager.glyphIndexForCharacter(at: i)
            x.append(layout.layoutManager.location(forGlyphAt: glyph).x)
            line.append(layout.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY)
        }
        return (layout.storage.string as NSString, x, line)
    }

    func testJustifyingNeverSpreadsLetters() {
        let samples = [["The lamplighters came out at dusk.", "“Again?” she asked. He nodded."],
                       ["The lamplighters came out at dusk, and one by one the streets turned gold. Extraordinarily complicated "
                        + "constellations illuminated the cartographer’s uncomfortable accommodation, and nobody understood why it was so."]]
        let space = unichar(32)
        var widened = 0
        for sample in samples {
            for width in [180, 260, 330] as [CGFloat] {
                for size in [19, 26, 34, 40] as [Double] {
                    for spacing in [0, 1.5] as [Double] {
                        let plain = places(sample, size: size, width: width, justify: false, spacing: spacing)
                        let full = places(sample, size: size, width: width, justify: true, spacing: spacing)
                        XCTAssertEqual(plain.text, full.text, "no character is added")
                        for i in 1..<full.text.length where full.line[i] == full.line[i - 1] && plain.line[i] == plain.line[i - 1] {
                            let grown = (full.x[i] - full.x[i - 1]) - (plain.x[i] - plain.x[i - 1])
                            if full.text.character(at: i - 1) == space {
                                XCTAssertGreaterThan(grown, -0.6)
                                XCTAssertLessThanOrEqual(grown, CGFloat(size) * 0.4 + 0.6, "gaps grow moderately")
                                if grown > 0.6 { widened += 1 }
                            } else {
                                XCTAssertEqual(grown, 0, accuracy: 0.6, "“\(full.text.substring(with: NSRange(location: i - 1, length: 2)))” is spread at \(size) pt, \(width) wide")
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(widened, 20, "lines are still filled")
    }

    func testJustifyingALongChapterIsQuick() {
        let paragraph = String(repeating: "The lamplighters came out at dusk, and one by one the streets of the harbour turned gold. ", count: 6)
        let start = Date()
        let text = places([paragraph], size: 19, width: 330, justify: true).text
        XCTAssertGreaterThan(text.length, 500)
        let once = Date().timeIntervalSince(start)
        let long = Array(repeating: paragraph, count: 80)
        var settings = ReaderSettings()
        settings.fontSize = 19
        let detail = ChapterDetail(id: "c", novelId: "n", title: "T", number: 1, contentParagraphs: long)
        for justify in [false, true] {
            settings.justify = justify
            let from = Date()
            let rendered = ChapterRenderer(settings: settings, palette: .resolve(.light, systemDark: false), contentWidth: 330)
                .render(title: "T", blocks: ChapterContent.blocks(for: detail))
            _ = ChapterLayout(chapterId: "c", text: rendered, pageSize: CGSize(width: 330, height: 560))
            let took = Date().timeIntervalSince(from)
            print("layout of \(rendered.length) characters, justify \(justify): \(Int(took * 1000)) ms (first \(Int(once * 1000)) ms)")
            XCTAssertLessThan(took, 4)
        }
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

final class DictionaryTests: XCTestCase {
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
    @MainActor
    func testHowManyBooksAreComing() {
        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let books = BookPackages(store: store)
        books.api = APIClient(transport: SampleTransport(), credentials: Credentials(baseURL: "https://sample.example", apiKey: "k"))
        for id in ["b-1", "b-2"] { books.download(Publication(id: id, title: id, activeRevisionId: "r")) }
        XCTAssertEqual(books.coming, 2)
        books.cancel("b-1")
        XCTAssertEqual(books.coming, 1)
        books.cancel("b-2")
        XCTAssertEqual(books.coming, 0)
    }

    func testAssetPathsAreFoundOnceWithoutQueries() {
        let html = #"<img src="/api/v1/publications/b-1/assets/r9"><p style="background:url('/api/v1/publications/b-1/assets/r10?x=1')">"#
            + #"<img src="/api/v1/publications/b-1/assets/r9">"#
        XCTAssertEqual(BookPackages.assetPaths(in: html, publication: "b-1"),
                       ["/api/v1/publications/b-1/assets/r9", "/api/v1/publications/b-1/assets/r10"])
    }

    func testJavaScriptStringsAreEscaped() {
        XCTAssertEqual(BookHTML.js("a\"b</script>"), #""a\"b<\/script>""#)
    }

    /// A highlight is found again over italics and paragraphs, and at the copy that was marked.
    func testHighlightFindsItsOwnCopy() throws {
        let js = try XCTUnwrap(JSContext())
        js.evaluateScript(BookHTML.copyScript)
        js.setObject("One warm map. She said so.\n Two warm map. She said no. One warm map. She left.", forKeyedSubscript: "text" as NSString)
        func found(_ call: String) -> String? { js.evaluateScript("(c => c ? text.slice(c.from, c.to) + '@' + c.from : null)(\(call))").flatMap { $0.isNull ? nil : $0.toString() } }
        XCTAssertEqual(found("copyOf(text, 'warm map', 'Two ', '. She', NaN, 0)"), "warm map@32")
        XCTAssertEqual(found("copyOf(text, 'so.\\n\\nTwo', 'She said ', '', NaN, 0)"), "so.\n Two@23", "over a paragraph's end")
        XCTAssertEqual(found("copyOf(text, 'warm map', 'One ', '. She le', NaN, 0)"), "warm map@59", "told apart by what follows")
        XCTAssertEqual(found("copyOf(text, 'warm map', '', '', 0.6, 0.3)"), "warm map@59", "told apart by where it was")
        XCTAssertNil(found("copyOf(text, 'cold map', '', '', NaN, 0)"))
    }

    func testDocumentEmbedsTokenAndDelaysReflowReportingUntilPlaced() {
        let item = PublicationReadingOrderItem(
            position: 0,
            resource: PublicationResource(id: "res-0", href: "ch0.xhtml", mediaType: "application/xhtml+xml",
                                          contentHtml: "<p>Hello</p>", textLength: 5),
            linear: true,
            readable: true
        )
        let html = BookHTML.document(items: [item], revision: "r1", settings: ReaderSettings(),
                                     palette: .resolve(.light, systemDark: false), publisherCSS: "", token: 7)
        XCTAssertTrue(html.contains("const docToken = 7;"))
        XCTAssertTrue(html.contains("<style id=\"nv-text\">" + BookHTML.textStyle(ReaderSettings(), tablet: false) + "</style>"), "swapped in place later")
        XCTAssertTrue(html.contains("let placed = false;"))
        XCTAssertTrue(html.contains("if (!placed) return;"))
        XCTAssertTrue(html.contains("post({ type: 'ready', token: docToken, resource: firstResource() });"))
    }
}

final class ReaderPageBreakTests: XCTestCase {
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

/// The background slice and the open app work on the same queue, one at a time.
@MainActor
final class DownloadQueueTests: XCTestCase {
    /// Answers with a chapter after a moment, or not in time.
    private final class ChapterTransport: Transport, @unchecked Sendable {
        var asked: [String] = []
        var slow = Set<String>()
        /// The server itself, not one of its sources.
        var down = false
        /// What the chapters show, and how often each picture fails before it comes.
        var pictures: [String: [String]] = [:]
        var broken: [String: Int] = [:]
        var picturesAsked: [String] = []
        var underway = 0
        var most = 0
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let id = request.url!.lastPathComponent
            if down { throw URLError(.timedOut) }
            if id == "genres" { return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }
            func answer(_ status: Int, _ text: String) -> (Data, HTTPURLResponse) {
                (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            if id == "covers" {
                let name = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "url" }?.value?.components(separatedBy: "/").last ?? ""
                picturesAsked.append(name)
                guard let left = broken[name], left > 0 else { return answer(200, "picture") }
                broken[name] = left - 1
                return answer(502, "")
            }
            if let shown = pictures[id] {
                asked.append(id)
                let blocks = shown.map { #"{"tag":"p","text":"","html":"<img src='https://pictures.example.invalid/\#($0)'>"}"# }.joined(separator: ",")
                return answer(200, #"{"id":"\#(id)","novelId":"n","title":"\#(id)","number":1,"contentBlocks":[\#(blocks)]}"#)
            }
            asked.append(id)
            underway += 1
            most = max(most, underway)
            try? await Task.sleep(nanoseconds: 50_000_000)
            underway -= 1
            if slow.contains(id) { throw URLError(.timedOut) }
            let body = #"{"id":"\#(id)","novelId":"n","title":"\#(id)","number":1,"contentParagraphs":["text"]}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private var root = FileManager.default.temporaryDirectory
    private func kept(_ picture: String) -> Bool {
        OfflineStore(root: root).hasPicture("https://pictures.example.invalid/" + picture, novel: "n")
    }

    /// A picture that stumbles is asked for again, after those of the other chapters; one that is
    /// broken for good is given up.
    func testPicturesAreAskedForAgain() async {
        let (queue, transport, _) = make(2)
        queue.restFor = { _ in 0.2 }
        transport.pictures = ["c1": ["bad.png", "slow.png", "one.png"], "c2": ["two.png"]]
        transport.broken = ["bad.png": 99, "slow.png": 1]
        queue.resume()
        await settle(queue) { transport.picturesAsked.filter { $0 == "bad.png" }.count == DownloadRetry.tries && kept("slow.png") }
        try? await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(transport.picturesAsked, ["bad.png", "slow.png", "one.png", "two.png", "bad.png", "slow.png", "bad.png"])
        for picture in ["slow.png", "one.png", "two.png"] { XCTAssertTrue(kept(picture), picture) }
        XCTAssertFalse(kept("bad.png"))
        XCTAssertEqual(OfflineStore(root: root).read([String].self, key: "download-pictures"), [], "nothing is waited for any more")
    }

    private func make(_ count: Int) -> (DownloadQueue, ChapterTransport, [ChapterSummary]) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = OfflineStore(root: root)
        let queue = DownloadQueue(store: store)
        let transport = ChapterTransport()
        let list = (1...count).map { ChapterSummary(id: "c\($0)", novelId: "n", title: "c\($0)", number: Double($0)) }
        // As left behind by an app that was closed.
        store.write(list.map { DownloadQueue.Job(id: $0.id, novelId: "n", title: $0.title) }, key: "download-queue")
        queue.api = APIClient(transport: transport, credentials: Credentials(baseURL: "https://x.example.invalid", apiKey: "k"))
        return (queue, transport, list)
    }

    private func settle(_ queue: DownloadQueue, until done: () -> Bool) async {
        for _ in 0..<250 where !done() { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    func testOpeningTheAppDuringABackgroundSlice() async {
        let (queue, transport, list) = make(6)
        async let slice = queue.drain(limit: 3)
        await settle(queue) { !transport.asked.isEmpty }
        queue.resume()
        let done = await slice
        XCTAssertEqual(done, 3)
        await settle(queue) { queue.pendingCount == 0 }
        XCTAssertEqual(transport.most, 1, "never two at once")
        XCTAssertEqual(transport.asked, list.map(\.id), "each once, in order")
        XCTAssertEqual(queue.downloaded.count, 6)
        XCTAssertTrue(queue.failed.isEmpty)
    }

    func testASlowChapterLetsTheOthersPass() async {
        let (queue, transport, _) = make(3)
        transport.slow = ["c1"]
        queue.resume()
        await settle(queue) { queue.downloaded.count == 2 }
        XCTAssertFalse(queue.waiting, "the server is there")
        XCTAssertEqual(Array(transport.asked.prefix(3)), ["c1", "c2", "c3"])
        XCTAssertEqual(queue.downloaded, ["c2", "c3"])
        XCTAssertEqual(queue.pendingCount, 1, "still to come")
        queue.cancelAll()
    }

    func testAServerThatIsDownCostsNoTries() async {
        let (queue, transport, list) = make(3)
        transport.down = true
        queue.resume()
        await settle(queue) { queue.waiting }
        XCTAssertTrue(queue.waiting)
        XCTAssertEqual(queue.queue.map(\.id), list.map(\.id), "in their order")
        XCTAssertTrue(queue.queue.allSatisfy { $0.tried == nil })
        XCTAssertTrue(queue.failed.isEmpty)
        queue.cancelAll()
    }
}

extension DownloadQueueTests {
    func testBackgroundDrainKeepsPendingPicturesFromEarlierChapters() async {
        final class OfflinePictures: Transport, @unchecked Sendable {
            let inner: ChapterTransport
            var failPictures = true
            init(_ inner: ChapterTransport) { self.inner = inner }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                if failPictures, request.url!.absoluteString.contains("pic-1") {
                    throw URLError(.notConnectedToInternet)
                }
                return try await inner.send(request)
            }
        }

        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let inner = ChapterTransport()
        inner.pictures = ["c1": ["pic-1"], "c2": ["pic-2"]]
        let transport = OfflinePictures(inner)
        let api = APIClient(transport: transport, credentials: Credentials(baseURL: "https://sample.example", apiKey: "k"))

        store.write([DownloadQueue.Job(id: "c1", novelId: "n1", title: "One")], key: "download-queue")
        let first = DownloadQueue(store: store)
        first.api = api
        _ = await first.drain(limit: 1)
        XCTAssertEqual(store.read([String].self, key: "download-pictures"), ["c1"])

        transport.failPictures = false
        store.write([DownloadQueue.Job(id: "c2", novelId: "n1", title: "Two")], key: "download-queue")
        let background = DownloadQueue(store: store)
        background.api = api
        _ = await background.drain(limit: 1)

        XCTAssertEqual(inner.picturesAsked.sorted(), ["pic-1", "pic-2"])
        // Written beside the work, so a moment later.
        func there(_ name: String) -> Bool { store.hasPicture("https://pictures.example.invalid/\(name)", novel: "n") }
        for _ in 0..<40 where !there("pic-1") || !there("pic-2") { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(there("pic-1"), "the earlier chapter's picture is lost")
        XCTAssertTrue(there("pic-2"))
    }
}
