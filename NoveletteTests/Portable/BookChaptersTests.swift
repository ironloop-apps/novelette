import XCTest
@testable import Novelette

final class BookChaptersTests: XCTestCase {
    private func item(_ id: String, _ title: String, _ resource: String?, _ fragment: String? = nil, _ children: [PublicationNavigationItem]? = nil) -> PublicationNavigationItem {
        PublicationNavigationItem(id: id, title: title, resourceId: resource, fragment: fragment, children: children)
    }

    private func order(_ ids: String...) -> [(id: String, title: String?)] { ids.map { ($0, nil) } }

    func testAChapterCutIntoFilesIsOneChapter() {
        let book = BookChapters(navigation: [item("1", "One", "a"), item("2", "Two", "d")], order: order("cover", "a", "b", "c", "d"))
        XCTAssertNil(book.chapter(section: 0))
        XCTAssertEqual([1, 2, 3, 4].map { book.chapter(section: $0) }, [0, 0, 0, 1])
    }

    func testChaptersInsideOneFileAreTheirOwn() {
        let book = BookChapters(navigation: [item("p", "Part One", "a", nil, [item("1", "One", "a"), item("2", "Two", "a", "two")]), item("3", "Three", "b")],
                                order: order("a", "b"))
        XCTAssertEqual(book.marks.map(\.title), ["One", "Two", "Three"], "the same spot twice is one place")
        XCTAssertEqual(book.chapter(section: 0, report: ChapterReport(mark: 1)), 1, "the page knows best")
        XCTAssertEqual(book.chapter(section: 1, report: ChapterReport(mark: nil)), 1, "the last to begin before it runs on")
    }

    func testWithoutContentsEachFileCounts() {
        let book = BookChapters(navigation: [], order: [("a", "Dawn"), ("b", nil)])
        XCTAssertEqual(book.marks.map(\.title), ["Dawn", "Chapter 2"])
    }

    func testPagesCountAcrossTheFiles() {
        let book = BookChapters(navigation: [item("1", "One", "a"), item("2", "Two", "d")], order: order("a", "b", "c", "d"))
        let lengths = [1000, 2000, 1000, 3000]
        var pages = ChapterPages()
        // Four pages of 250 characters.
        var here = ChapterReport(mark: 0, page: 0, from: 0, to: 4, count: 4, lead: 0, tail: 4)
        pages.note(section: 0, here)
        var place = pages.place(section: 0, here, in: book, lengths: lengths)
        XCTAssertEqual(place.page, 1)
        XCTAssertEqual(place.count, 16, "by the length of the text to come")
        here.page = 3
        XCTAssertEqual(pages.place(section: 0, here, in: book, lengths: lengths).page, 4)
        // The next file goes on where that one stopped, though it has a page more than expected.
        let next = ChapterReport(mark: nil, page: 0, from: 0, to: 9, count: 9, lead: 9, tail: 9)
        pages.note(section: 1, next)
        place = pages.place(section: 1, next, in: book, lengths: lengths)
        XCTAssertEqual(place.page, 5)
        XCTAssertEqual(place.count, 4 + 9 + 5)
        // Larger text: what was counted before is of other pages.
        let larger = ChapterReport(mark: nil, page: 0, from: 0, to: 20, count: 20, lead: 20, tail: 20)
        pages.note(section: 1, larger)
        XCTAssertEqual(pages.place(section: 1, larger, in: book, lengths: lengths).page, 11)
    }

    func testPagesOfAChapterInsideAFile() {
        let book = BookChapters(navigation: [item("1", "One", "a", "x"), item("2", "Two", "a", "y"), item("3", "Three", "c", "z")], order: order("a", "b", "c"))
        var pages = ChapterPages()
        let first = ChapterReport(mark: 0, page: 2, from: 1, to: 5, count: 9, lead: 1, tail: 4)
        pages.note(section: 0, first)
        let one = pages.place(section: 0, first, in: book, lengths: nil)
        XCTAssertEqual([one.page, one.count], [2, 4], "it ends where the next begins")
        let last = ChapterReport(mark: 1, page: 8, from: 5, to: 9, count: 9, lead: 1, tail: 4)
        let two = pages.place(section: 0, last, in: book, lengths: [900, 100, 900])
        XCTAssertEqual(two.page, 4)
        XCTAssertGreaterThan(two.count, 4, "and runs on into the files after it")
    }

    func testTheStoryEndsBeforeTheThanks() {
        func end(_ titles: [String], lengths: [Int]? = nil) -> String? {
            let book = BookChapters(navigation: titles.enumerated().map { item("\($0)", $1, "r\($0)") }, order: titles.indices.map { ("r\($0)", nil) })
            return book.storyEnd(lengths: lengths).map { book.marks[$0].title }
        }
        XCTAssertEqual(end(["Cover", "One", "Epilogue", "Acknowledgements", "About the Author"]), "Epilogue")
        XCTAssertEqual(end(["One", "Two", "Author’s Note"]), "Two")
        XCTAssertNil(end(["One", "Two"]), "it simply ends")
        XCTAssertNil(end(["Notes", "Index"]), "nothing but notes")
        XCTAssertNil(end(["One", "Preview", "Index"], lengths: [10, 100, 5]), "most of the book can't come after its end")
        for title in ["The Interview Room", "Extraction", "Cover of Night", "Notes from the Dark", "Copyrighted", "More from Less", "Praise for the Dead"] {
            XCTAssertFalse(BookChapters.isBackMatter(title), title)
        }
    }

    // MARK: A chapter's end

    func testAChapterEndsWhereTheNextBegins() {
        let html = "<body><div class=\"c\">\n<h2 id=\"two\">Two</h2><p>Text</p><h2 id=\"three\">Three</h2></div>"
        XCTAssertTrue(BookChapters.isAtTop("two", of: html))
        XCTAssertFalse(BookChapters.isAtTop("three", of: html))
        XCTAssertFalse(BookChapters.isAtTop("four", of: html))
        XCTAssertFalse(BookChapters.isAtTop("x", of: "<img src=\"map.png\"><p id=\"x\">"), "a picture comes first")
        let book = BookChapters(navigation: [item("1", "One", "a"), item("2", "Two", "c", "two"), item("3", "Three", "c", "three"), item("4", "Four", "d", "four")],
                                order: order("a", "b", "c", "d")) { $0 == "c" && BookChapters.isAtTop($1, of: html) }
        func ends(_ section: Int, mark: Int?, last: Bool = true) -> Bool { book.ends(section: section, report: ChapterReport(mark: mark, last: last)) }
        XCTAssertFalse(ends(0, mark: 0), "it runs on into the next file")
        XCTAssertTrue(ends(1, mark: nil))
        XCTAssertFalse(ends(1, mark: nil, last: false), "not its last page")
        XCTAssertTrue(ends(2, mark: 1), "the next is in the same file")
        XCTAssertFalse(ends(2, mark: 2), "its last lines are in the next file")
        XCTAssertTrue(ends(3, mark: 3), "the last chapter")
        XCTAssertFalse(book.ends(section: 1, report: nil))
    }

    func testTheContentsMarkTheSavedPlacesChapter() {
        let book = BookChapters(navigation: [item("1", "One", "a"), item("2", "Two", "b", "x"), item("3", "Three", "b", "y")], order: order("a", "b", "c"))
        XCTAssertEqual(book.entry(saved: "3", section: 1), "3", "one of several in the section")
        XCTAssertEqual(book.entry(saved: "1", section: 1), "1", "running on into it")
        XCTAssertEqual(book.entry(saved: "1", section: 2), "3", "saved before the place moved on")
        XCTAssertEqual(book.entry(saved: nil, section: 1), "2")
        XCTAssertEqual(book.entry(saved: "gone", section: 0), "1", "imported again since")
    }
}
