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
