import XCTest
@testable import Novelette

final class SavedPassagesTests: XCTestCase {
    private func entry(_ word: String, kind: WordbankEntry.Kind = .passage, title: String? = nil, book: String? = nil, resource: String? = nil,
                       at progression: Double? = nil, chapter: ChapterSpot? = nil, saved: Double = 0) -> WordbankEntry {
        WordbankEntry(kind: kind, word: word, sentence: "", publicationId: book, publicationTitle: title, resourceId: resource,
                      progression: progression, createdAt: Date(timeIntervalSince1970: saved), chapter: chapter)
    }

    private let spot = ChapterSpot(novelId: "n1", chapterId: "c4", title: "The Lens", offset: 812)

    func testWhereAnEntryLeads() {
        XCTAssertEqual(SavedPassages.place(entry("a", title: "Notes", book: "b1", resource: "r2")), .book(id: "b1", resource: "r2"))
        XCTAssertEqual(SavedPassages.place(entry("a", title: "Ember", chapter: spot)), .chapter(spot))
        XCTAssertEqual(SavedPassages.place(entry("a", title: "Ember")), .lost, "from a novel, by an older version")
        XCTAssertEqual(SavedPassages.place(entry("a", title: " ")), .nowhere, "looked up in Settings")
    }

    func testGroupsByTitleTheLatestFirst() {
        let list = [entry("1", title: "Ember", chapter: spot), entry("2", title: "Notes", book: "b1"), entry("3", title: "ember"),
                    entry("4"), entry("5", title: "Notes", book: "b1"), entry("6", title: "Notes", book: "b2")]
        let groups = SavedPassages.groups(list)
        XCTAssertEqual(groups.map(\.title), ["Ember", "Notes", nil, "Notes"], "two books of one name stay apart")
        XCTAssertEqual(groups.map { $0.entries.map(\.word) }, [["1", "3"], ["2", "5"], ["4"], ["6"]], "an old one joins its novel")
        XCTAssertEqual(Set(groups.map(\.id)).count, 4)
        XCTAssertEqual(SavedPassages.groups([entry("1", title: "A"), entry("2", title: "a")]).count, 1)
    }

    func testSearch() {
        var word = entry("burning", kind: .word, title: "Notes from a Lighthouse", book: "b1")
        (word.lemma, word.sentence) = ("burn", "The café’s lamp was burning.")
        let list = [word, entry("A quiet line", title: "Ember", chapter: spot)]
        for query in ["lamp lighthouse", "CAFE'S", " burn "] { XCTAssertEqual(SavedPassages.search(query, in: list).map(\.word), ["burning"], query) }
        XCTAssertEqual(SavedPassages.search("lens", in: list).map(\.word), ["A quiet line"], "by its chapter")
        XCTAssertEqual(SavedPassages.search("  ", in: list).count, 2)
        XCTAssertTrue(SavedPassages.search("lamp ember", in: list).isEmpty)
    }

    func testHighlightsStandAsInTheBook() {
        let list = [entry("late", resource: "r3", at: 0.1), entry("gone", resource: "old", at: 0), entry("second", resource: "r1", at: 0.5, saved: 2),
                    entry("first", resource: "r1", at: 0.5, saved: 1)]
        XCTAssertEqual(SavedPassages.inOrder(list, sections: ["r1", "r2", "r3"]).map(\.word), ["first", "second", "late", "gone"])
    }

    func testTheChapterOfAHighlight() {
        let contents: [(title: String, resource: String?)] = [("Part 1", nil), ("One", "r1"), ("A scene", "r1"), ("Two", "r3")]
        let names = SavedPassages.chapters(sections: ["r0", "r1", "r2", "r3"], contents: contents)
        XCTAssertEqual(names["r1"], "One")
        XCTAssertEqual(names["r2"], "One", "a section without a name goes on from the one before")
        XCTAssertEqual(names["r3"], "Two")
        XCTAssertNil(names["r0"])
        XCTAssertNil(names["old"])
    }

    /// One entry this version can't read: the others are here, and it is still in the file afterwards.
    func testOneBadEntryTakesNothingWithIt() throws {
        let strange = #"{"id":"x","kind":"clip","word":"a sound","seconds":2.5,"from":{"n":3,"on":true,"by":null},"tags":["a"]}"#
        let good = String(decoding: try JSONEncoder().encode(entry("a line", title: "Ember", chapter: spot, saved: 5)), as: UTF8.self)
        let file = "[" + strange + "," + good + "]"
        var saved = try JSONDecoder().decode(SavedEntries.self, from: Data(file.utf8))
        XCTAssertEqual(saved.entries.map(\.word), ["a line"])
        XCTAssertEqual(saved.unread.count, 1)
        saved.entries.insert(entry("another"), at: 0)

        let again = try JSONDecoder().decode(SavedEntries.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(again.entries, saved.entries)
        XCTAssertEqual(again.unread, saved.unread)
        XCTAssertEqual(again.unread.first, try JSONDecoder().decode(KeptJSON.self, from: Data(strange.utf8)), "as it was")
        // With nothing strange in it an older version reads it as before.
        let plain = try JSONEncoder().encode(SavedEntries(entries: saved.entries))
        XCTAssertEqual(try JSONDecoder().decode([WordbankEntry].self, from: plain), saved.entries)
    }

    /// Not a list at all: a copy is kept before anything is written over it, and outlives another server.
    func testADamagedFileIsKept() throws {
        let store = OfflineStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.setAside(key: "wordbank")
        XCTAssertNil(store.read(Int.self, key: "wordbank-unread"), "nothing there yet")
        store.write(7, key: "wordbank")
        XCTAssertNil(store.read(SavedEntries.self, key: "wordbank"))
        store.setAside(key: "wordbank")
        store.write(SavedEntries(entries: [entry("a line")]), key: "wordbank")
        store.setAside(key: "wordbank")
        store.write(1, key: "wordbank-sync")
        store.wipe()
        XCTAssertEqual(store.read(Int.self, key: "wordbank-unread"), 7, "the first copy stays")
        XCTAssertEqual(store.read(SavedEntries.self, key: "wordbank")?.entries.count, 1)
        XCTAssertNil(store.read(Int.self, key: "wordbank-sync"))
    }

    /// What an older version wrote is read, and an older version reads what this one writes.
    func testStoredByAnotherVersion() throws {
        let old = #"[{"id":"6E1C3C52-0C0B-4B8D-9E0B-0B6F7A3C2B11","kind":"passage","word":"a line","sentence":"","publicationTitle":"Ember","createdAt":0}]"#
        XCTAssertNil(try JSONDecoder().decode([WordbankEntry].self, from: Data(old.utf8))[0].chapter)
        struct Before: Codable { var id: UUID; var kind: WordbankEntry.Kind; var word: String; var sentence: String; var publicationTitle: String?; var createdAt: Date }
        let now = try JSONEncoder().encode([entry("a line", title: "Ember", chapter: spot)])
        XCTAssertEqual(try JSONDecoder().decode([Before].self, from: now)[0].word, "a line")
        XCTAssertEqual(try JSONDecoder().decode([WordbankEntry].self, from: now)[0].chapter, spot)
    }

    // MARK: Sharing and notes

    func testSharingOne() {
        let quote = entry(" A quiet line. ", title: "Notes", book: "b1")
        XCTAssertEqual(SavedPassages.shared(quote, author: "Ada Fenwick"), "“A quiet line.”\n— Notes, Ada Fenwick")
        XCTAssertEqual(SavedPassages.shared(quote, author: " "), "“A quiet line.”\n— Notes")
        XCTAssertEqual(SavedPassages.shared(entry("A quiet line"), author: "Ada"), "“A quiet line”")
        var word = entry("burning", kind: .word, title: "Notes")
        XCTAssertEqual(SavedPassages.shared(word, author: nil), "burning\n— Notes")
        word.sentence = "The lamp was burning."
        XCTAssertEqual(SavedPassages.shared(word, author: nil), "burning\n“The lamp was burning.”\n— Notes")
        word.sentence = "Burning"
        XCTAssertEqual(SavedPassages.shared(word, author: nil), "burning\n— Notes")
    }

    func testNotes() throws {
        XCTAssertNil(SavedPassages.note(" \n"))
        XCTAssertEqual(SavedPassages.note(" Ask Tom. \n"), "Ask Tom.")
        var noted = entry("a line", title: "Notes")
        noted.note = "Compare the storm"
        XCTAssertEqual(SavedPassages.search("storm", in: [noted, entry("a line")]).count, 1, "found by the note")
        XCTAssertFalse(SavedPassages.shared(noted, author: nil).contains("storm"), "one's own words aren't shared with the quote")
        XCTAssertEqual(try JSONDecoder().decode(WordbankEntry.self, from: JSONEncoder().encode(noted)).note, "Compare the storm")
    }

    // MARK: Opening one

    func testAPassageIsOnlyLookedAt() {
        let list = (1...6).map { ChapterSummary(id: "c\($0)", novelId: "n1", title: "\($0)", number: Double($0)) }
        XCTAssertEqual(ReadMarks.left(of: ["c5"], for: "c2", in: list), "c5")
        XCTAssertEqual(ReadMarks.left(of: ["c5"], for: "c4", in: list), "c5", "next door too")
        XCTAssertEqual(ReadMarks.left(of: ["c5"], for: "c5", in: list), "c5", "in the chapter being read")
        XCTAssertEqual(ReadMarks.left(of: ["c2", "c5"], for: "c3", in: list), "c5", "the later place")
        XCTAssertNil(ReadMarks.left(of: [], for: "c3", in: list), "never read")
        XCTAssertNil(ReadMarks.left(of: ["x"], for: "c3", in: list))
    }
}
