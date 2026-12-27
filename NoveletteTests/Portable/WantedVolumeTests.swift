import XCTest
@testable import Novelette

final class WantedVolumeTests: XCTestCase {
    private func book(_ id: String, _ index: Double?, series: String? = "Tides", title: String? = nil) -> Publication {
        Publication(id: id, title: title ?? id, author: "Ada Fenwick", seriesTitle: series, seriesIndex: index, activeRevisionId: "r")
    }

    func testAGapIsToGet() {
        let all = [book("b1", 1), book("b4", 4)]
        let wanted = SeriesLogic.wanted(after: all[0], in: all)
        XCTAssertEqual(wanted, WantedVolume(series: "Tides", number: 2, author: "Ada Fenwick", known: true), "the first one missing")
        XCTAssertEqual(wanted?.buttonTitle, "Get Book 2")
        XCTAssertEqual(wanted?.name, "Book 2 of Tides")
    }

    func testAfterTheLastOneItIsOnlyLookedFor() {
        let all = [book("b1", 1), book("b2", 2)]
        XCTAssertNil(SeriesLogic.wanted(after: all[0], in: all), "the next one is here")
        let wanted = SeriesLogic.wanted(after: all[1], in: all)
        XCTAssertEqual(wanted?.number, 3)
        XCTAssertEqual(wanted?.buttonTitle, "Look for Book 3", "nobody knows whether there is one")
        XCTAssertEqual(SeriesLogic.wanted(after: book("b", 2.5), in: [])?.number, 3)
    }

    func testNothingWhereTheNumbersSayNothing() {
        XCTAssertNil(SeriesLogic.wanted(after: book("b", nil), in: []))
        XCTAssertNil(SeriesLogic.wanted(after: book("b", 1, series: " "), in: []))
        XCTAssertNil(SeriesLogic.wanted(after: book("b", 2019), in: []), "a year")
        let unnumbered = [book("b1", 1), book("bx", nil, series: "tides ")]
        XCTAssertNil(SeriesLogic.wanted(after: unnumbered[0], in: unnumbered), "it may be the one")
        let far = [book("b1", 1), book("b40", 40)]
        XCTAssertNil(SeriesLogic.wanted(after: far[0], in: far))
    }

    func testTheChoices() {
        let wanted = WantedVolume(series: "Tides", number: 3, author: "Ada Fenwick", known: true)
        let found = [
            HardcoverHit(bookId: 1, title: "Notes from a Lighthouse: A Novel", authors: ["Ada Fenwick"]),
            HardcoverHit(bookId: 2, title: "The Last Lamp", authors: ["Ada Fenwick", "Someone Else"], year: 2021, slug: "the-last-lamp", coverUrl: "c"),
            HardcoverHit(bookId: 3, title: "Tides", authors: ["Ada Marsh"]),
            HardcoverHit(bookId: 4, title: "Tides, Volume 3", authors: ["Fenwick, Ada"]),
            HardcoverHit(bookId: 2, title: "The Last Lamp", authors: ["Ada Fenwick"]),
            HardcoverHit(bookId: 5, title: "Tides 13", authors: ["Ada Fenwick"]),
        ]
        let choices = SeriesLogic.choices(found, for: wanted, owned: [book("b1", 1, title: "Notes From a Lighthouse")])
        XCTAssertEqual(choices.map(\.hardcoverId), [4, 2, 5], "the number first; no other author's, none that is here, none twice")
        XCTAssertEqual(choices[1].url, "https://hardcover.app/books/the-last-lamp")
        XCTAssertEqual(choices[1].cover, "c")
        XCTAssertNil(choices[0].reason, "nobody recommended it")
    }

    func testBooksOfOneSeriesBeforeAColonStayApart() {
        let wanted = WantedVolume(series: "Mistfall", number: 2, author: nil, known: false)
        let found = [HardcoverHit(bookId: 1, title: "Mistfall: The Well"), HardcoverHit(bookId: 2, title: "Mistfall: The First Empire")]
        XCTAssertEqual(SeriesLogic.choices(found, for: wanted, owned: [book("a", 1, title: "Mistfall: The First Empire")]).map(\.hardcoverId), [1])
    }

    func testByNameAlone() {
        let byName = WantedVolume(series: "Tides", number: 3, author: "Ada Fenwick", known: false).byName
        XCTAssertEqual(byName.title, "Tides 3")
        XCTAssertNil(byName.number, "two searches without a number are not the same book")
        XCTAssertEqual(DiscoverBook(hardcoverId: 7, title: "a").number, 7)
    }
}
