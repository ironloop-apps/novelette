import XCTest
@testable import Novelette

/// The Library's shelves: what each filter, search and sort leaves on show.
final class LibraryQueryTests: XCTestCase {
    private func novel(_ id: String, title: String? = nil, source: String = "a", unread: Int? = nil, status: String? = nil,
                       latest: String? = nil, lastRead: String? = nil, categories: [Int]? = nil) -> LibraryNovel {
        LibraryNovel(id: id, source: source, title: title ?? id, latestChapterAt: latest, unreadCount: unread, status: status,
                     lastReadAt: lastRead, notifyNewChapters: false, autoDownloadNewChapters: false, categoryIds: categories)
    }

    private lazy var library = [
        novel("ember", source: "a", unread: 3, status: "Ongoing", latest: "2026-01-03T00:00:00Z", categories: [1]),
        novel("tide", source: "b", unread: 0, status: "Completed", latest: "2026-01-01T00:00:00Z", categories: [1, 2]),
        novel("lamp", source: "a", unread: 1, status: "completed", latest: "2026-01-02T00:00:00Z", categories: nil),
    ]

    private func ids(_ query: NovelShelfQuery) -> [String] { query.apply(to: library).map(\.id) }

    func testCategoryAndUncategorized() {
        XCTAssertEqual(ids(NovelShelfQuery(category: 2)), ["tide"])
        XCTAssertEqual(ids(NovelShelfQuery(category: NovelShelfQuery.uncategorized)), ["lamp"])
        XCTAssertEqual(ids(NovelShelfQuery()), ["ember", "lamp", "tide"], "newest latest chapter first")
    }

    func testUpdateStatusAndSourceFilters() {
        XCTAssertEqual(ids(NovelShelfQuery(update: .updates)), ["ember", "lamp"])
        XCTAssertEqual(ids(NovelShelfQuery(update: .caughtUp)), ["tide"])
        XCTAssertEqual(ids(NovelShelfQuery(status: .completed)), ["lamp", "tide"], "status matches in any case")
        XCTAssertEqual(ids(NovelShelfQuery(status: .ongoing)), ["ember"])
        XCTAssertEqual(ids(NovelShelfQuery(source: "a")), ["ember", "lamp"])
        XCTAssertEqual(ids(NovelShelfQuery(source: "a", sourceExclude: true)), ["tide"])
    }

    func testOnlyWhatIsOnThisDevice() {
        var query = NovelShelfQuery(downloadedOnly: true)
        XCTAssertEqual(query.apply(to: library, downloaded: ["lamp", "tide", "gone"]).map(\.id), ["lamp", "tide"])
        XCTAssertEqual(ids(query), [], "nothing is")
        XCTAssertEqual(query.activeFilters, 1)
        query.status = .completed
        query.update = .updates
        XCTAssertEqual(query.apply(to: library, downloaded: ["lamp", "tide"]).map(\.id), ["lamp"], "with the others")
        query.clearFilters()
        XCTAssertEqual(ids(query).count, 3)
        let books = [book("a", source: "x"), book("b", source: "y")]
        var shelf = BookShelfQuery(downloadedOnly: true)
        XCTAssertEqual(shelf.groups(books, downloaded: ["b"]).groups.first?.books.map(\.id), ["b"])
        XCTAssertEqual(shelf.activeFilters, 1)
        shelf.clearFilters()
        XCTAssertEqual(shelf.shown(books).count, 2)
    }

    func testCategoryFiltersIncludeAndExclude() {
        var query = NovelShelfQuery()
        query.cycleCategoryFilter(2)
        XCTAssertEqual(ids(query), ["tide"], "first tap includes")
        query.cycleCategoryFilter(2)
        XCTAssertEqual(ids(query), ["ember", "lamp"], "second tap excludes")
        query.cycleCategoryFilter(2)
        XCTAssertTrue(query.categoryFilters.isEmpty, "third tap clears")
        query.cycleCategoryFilter(NovelShelfQuery.uncategorized)
        XCTAssertEqual(ids(query), ["lamp"])
        XCTAssertEqual(query.activeFilters, 1)
        query.clearFilters()
        XCTAssertEqual(query.activeFilters, 0)
    }

    func testSourceSortsByTheNameShown() {
        let query = NovelShelfQuery(sort: .source)
        XCTAssertEqual(ids(query), ["ember", "lamp", "tide"])
        XCTAssertEqual(query.apply(to: library, sourceNames: ["a": "Zenith", "b": "Attic"]).map(\.id), ["tide", "ember", "lamp"])
    }

    func testFiltersSurviveStorage() {
        let filters = [2: 1, NovelShelfQuery.uncategorized: -1]
        XCTAssertEqual(NovelShelfQuery.decodeFilters(NovelShelfQuery.encodeFilters(filters)), filters)
        XCTAssertEqual(NovelShelfQuery.decodeFilters("{}"), [:])
        XCTAssertEqual(NovelShelfQuery.decodeFilters("not json"), [:])
    }

    func testSearchAndSorts() {
        XCTAssertEqual(ids(NovelShelfQuery(text: "EM")), ["ember"])
        XCTAssertEqual(ids(NovelShelfQuery(sort: .title)), ["ember", "lamp", "tide"])
        XCTAssertEqual(ids(NovelShelfQuery(sort: .unread)), ["ember", "lamp", "tide"])
        XCTAssertEqual(ids(NovelShelfQuery(sort: .latest, oldestFirst: true)), ["tide", "lamp", "ember"])
        XCTAssertEqual(ids(NovelShelfQuery(sort: .source)), ["ember", "lamp", "tide"])
        // Never-read novels sort by title among themselves, after the dated ones.
        XCTAssertEqual(ids(NovelShelfQuery(sort: .lastRead)), ["ember", "lamp", "tide"])
    }

    private func book(_ id: String, author: String? = nil, series: String? = nil, index: Double? = nil, progress: Double? = nil,
                      source: String? = nil) -> Publication {
        Publication(id: id, title: id, author: author, seriesTitle: series, seriesIndex: index, activeRevisionId: "r",
                    totalProgression: progress, source: source)
    }

    func testBooksGroupBySeriesAndAuthor() {
        let books = [book("b2", author: "Ann", series: "Lights", index: 2), book("b1", author: "Ann", series: "Lights", index: 1),
                     book("solo", author: nil), book("c", author: "Cy", series: "Ash", index: 1)]
        let series = BookShelfQuery(view: .series).groups(books)
        XCTAssertEqual(series.groups.map(\.title), ["Ash", "Lights"])
        XCTAssertEqual(series.groups.last?.books.map(\.id), ["b1", "b2"], "a series shelf is in reading order")
        XCTAssertEqual(series.loose, 1, "books in no series are counted, not shown")
        let authors = BookShelfQuery(view: .authors).groups(books)
        XCTAssertEqual(authors.groups.map(\.title), ["Ann", "Cy", "Unknown Author"])
        XCTAssertEqual(BookShelfQuery().groups(books).groups.count, 1)
    }

    func testBooksSearchSourceAndProgress() {
        let books = [book("a", author: "Ann", progress: 0.2, source: "x"), book("b", author: "Bo", progress: 0.9, source: "y")]
        XCTAssertEqual(BookShelfQuery(text: "bo").shown(books).map(\.id), ["b"], "search covers authors")
        XCTAssertEqual(BookShelfQuery(text: "tides").shown([book("c", series: "The Tides", index: 1)] + books).map(\.id), ["c"], "and series")
        XCTAssertEqual(BookShelfQuery.Sort.title.directions.1, "Z to A")
        XCTAssertEqual(NovelShelfQuery.Sort.latest.directions.0, "Newest First")
        XCTAssertEqual(BookShelfQuery(source: "x").shown(books).map(\.id), ["a"])
        XCTAssertEqual(BookShelfQuery(sort: .progress).shown(books).map(\.id), ["b", "a"])
        XCTAssertEqual(BookShelfQuery(sort: .progress, reversed: true).shown(books).map(\.id), ["a", "b"])
        XCTAssertEqual(BookShelfQuery.sources(books + books), ["x", "y"])
    }
}
