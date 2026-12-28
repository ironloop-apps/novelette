import XCTest
@testable import Novelette
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class BookExtrasTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    // MARK: Series

    func testSeriesStates() throws {
        let pending = try decode(SeriesRecap.self, """
        {"publicationId":"b3","series":{"key":"hc:1","title":"The Lighthouse Years","volume":3},"available":true,
         "items":[{"publicationId":"b1","title":"One","volume":1,"coverage":"full","status":"pending"},
                  {"publicationId":"b2","title":"Two","volume":2,"coverage":"read-so-far","status":"pending"}],
         "storySoFar":null}
        """)
        XCTAssertEqual(SeriesLogic.state(pending), .pending)
        XCTAssertEqual(SeriesLogic.placement(pending), "Book 3 of The Lighthouse Years")
        XCTAssertEqual(SeriesLogic.covered(pending), "Books 1–2")
        XCTAssertTrue(pending.items?[1].partial == true)

        var ready = pending
        ready.items?[0].status = "ready"
        ready.items?[0].recap = "It began with a letter."
        XCTAssertEqual(SeriesLogic.state(ready), .ready)

        var story = pending
        story.storySoFar = SeriesRecap.StorySoFar(text: "So far…", model: "qwen3:8b")
        XCTAssertEqual(SeriesLogic.state(story), .ready)

        // A ready flag with no text is still nothing to show.
        var blank = pending
        blank.items?[0].status = "ready"
        XCTAssertEqual(SeriesLogic.state(blank), .pending)

        let first = try decode(SeriesRecap.self, #"{"publicationId":"b1","series":{"title":"S","volume":1},"available":false,"items":[],"storySoFar":null}"#)
        XCTAssertEqual(SeriesLogic.state(first), .none, "the first book has nothing before it")
        let standalone = try decode(SeriesRecap.self, #"{"publicationId":"b9","series":null,"available":false,"items":[]}"#)
        XCTAssertEqual(SeriesLogic.state(standalone), .none)
        XCTAssertNil(SeriesLogic.placement(standalone))
        XCTAssertEqual(SeriesLogic.volumeLabel(2.5), "2.5")
        XCTAssertEqual(SeriesLogic.covered(try decode(SeriesRecap.self, #"{"available":true,"items":[{"title":"A","volume":1}]}"#)), "Book 1")
    }

    func testSeriesOfferRules() throws {
        let ready = try decode(SeriesRecap.self, #"{"available":true,"items":[{"title":"A","volume":1,"status":"ready","recap":"x"}]}"#)
        XCTAssertTrue(SeriesLogic.shouldOffer(ready, neverRead: true, returning: false, previouslyHasContent: false))
        XCTAssertTrue(SeriesLogic.shouldOffer(ready, neverRead: false, returning: true, previouslyHasContent: false))
        XCTAssertFalse(SeriesLogic.shouldOffer(ready, neverRead: false, returning: false, previouslyHasContent: false), "mid-book, no break: nothing")
        XCTAssertFalse(SeriesLogic.shouldOffer(ready, neverRead: false, returning: true, previouslyHasContent: true), "this book's own recap wins")
        XCTAssertFalse(SeriesLogic.shouldOffer(nil, neverRead: true, returning: false, previouslyHasContent: false))
    }

    // MARK: Word bank

    private func word(_ id: String, _ w: String, _ sentence: String = "A sentence.") -> SyncWord {
        SyncWord(id: id, word: w, sentence: sentence)
    }

    func testOlderWordsWithoutAnAnswerAreAskedForByIdInBatches() {
        var state = WordbankSyncState()
        let words = (1...250).map { word("w\($0)", "word\($0)") }
        WordbankSyncLogic.markSent(Array(words.dropLast(10)), in: &state)
        // The newest 500 came by date: these have their answers.
        let answered = [RemoteWord(id: "w1", status: "ready", updatedAt: "2026-01-01T00:00:00Z"), RemoteWord(id: "w2", status: "pending", updatedAt: "2026-01-01T00:00:00Z")]
        WordbankSyncLogic.merge(answered, into: &state, known: Set(words.map(\.id)))
        let ids = words.map(\.id)
        let asked = WordbankSyncLogic.unanswered(ids, state: state)
        XCTAssertEqual(asked.map(\.count), [100, 100, 38], "240 sent, two answered; the ten never sent aren't asked for")
        XCTAssertFalse(asked.joined().contains("w1"))
        XCTAssertFalse(asked.joined().contains("w245"))
        XCTAssertTrue(WordbankSyncLogic.unanswered(["w1", "w2"], state: state).isEmpty)
        // Their answers fold in.
        WordbankSyncLogic.merge([RemoteWord(id: "w3", status: "ready", updatedAt: "2025-01-01T00:00:00Z")], into: &state, known: Set(ids))
        XCTAssertNotNil(state.remote["w3"])
        XCTAssertEqual(state.since, "2026-01-01T00:00:00Z", "an older answer doesn't move the boundary back")
    }

    func testOnlyNewAndEditedWordsGoUp() {
        var state = WordbankSyncState()
        let words = [word("1", "susurrus"), word("2", "petrichor")]
        XCTAssertEqual(WordbankSyncLogic.uploads(words, state: state).flatMap { $0 }.map(\.id), ["1", "2"])
        WordbankSyncLogic.markSent(words, in: &state)
        XCTAssertTrue(WordbankSyncLogic.uploads(words, state: state).isEmpty, "nothing changed, nothing sent")
        let edited = [word("1", "susurrus", "A different sentence."), word("2", "petrichor")]
        XCTAssertEqual(WordbankSyncLogic.uploads(edited, state: state).flatMap { $0 }.map(\.id), ["1"])

        let many = (0..<450).map { word("w\($0)", "w") }
        XCTAssertEqual(WordbankSyncLogic.uploads(many, state: WordbankSyncState()).map(\.count), [200, 200, 50])
    }

    func testDeletesAndMerge() throws {
        var state = WordbankSyncState()
        WordbankSyncLogic.markSent([word("1", "a"), word("2", "b")], in: &state)
        WordbankSyncLogic.deleted("1", in: &state)
        WordbankSyncLogic.deleted("9", in: &state)
        XCTAssertEqual(state.pendingDeletes, ["1"], "only words the server had are deleted there")

        let page = try decode(RecommendationList<RemoteWord>.self, """
        {"items":[{"id":"2","word":"b","status":"ready","updatedAt":"2026-12-20T10:00:00.123456789Z",
                   "enrichment":{"meaning":"m","sense":"s","example":"e","hook":"h","model":"qwen3:8b"}},
                  {"id":"1","word":"a","status":"ready","updatedAt":"2026-12-20T11:00:00Z","enrichment":{"meaning":"gone"}},
                  {"id":"3","word":"c","status":"pending","updatedAt":"2026-12-20T09:00:00Z"}]}
        """)
        WordbankSyncLogic.merge(page.items ?? [], into: &state, known: ["2", "3"])
        XCTAssertNil(state.remote["1"], "a word deleted here is not brought back")
        XCTAssertEqual(state.since, "2026-12-20T11:00:00Z", "the next fetch starts after the newest answer")
        if case .ready(let e) = WordbankSyncLogic.display("2", state: state) { XCTAssertEqual(e.hook, "h") } else { XCTFail("2 is ready") }
        XCTAssertEqual(WordbankSyncLogic.display("3", state: state), .pending)
        XCTAssertEqual(WordbankSyncLogic.display("4", state: state), .notSynced)

        // An older answer never replaces a newer one.
        let stale = RemoteWord(id: "2", word: "b", status: "pending", updatedAt: "2026-12-19T00:00:00Z")
        WordbankSyncLogic.merge([stale], into: &state, known: ["2"])
        XCTAssertEqual(state.remote["2"]?.status, "ready")
        XCTAssertEqual(state.since, "2026-12-20T11:00:00Z")

        var failed = state
        failed.remote["3"]?.status = "failed"
        XCTAssertEqual(WordbankSyncLogic.display("3", state: failed), .failed)
    }

    // MARK: Shelves

    func testShelves() throws {
        let recs = try decode(RecommendationList<BookRecommendation>.self, """
        {"generatedAt":"2026-12-20T18:36:58Z","items":[
          {"publicationId":"p2","rank":2,"reason":"b"},{"publicationId":"p1","rank":1,"reason":"gothic horror with folklore"},
          {"publicationId":"gone","rank":3}]}
        """)
        let next = ShelfLogic.next(recs.items ?? [], dismissed: [], inLibrary: ["p1", "p2"])
        XCTAssertEqual(next.map(\.publicationId), ["p1", "p2"], "ranked, and only books still in the library")
        XCTAssertEqual(ShelfLogic.next(recs.items ?? [], dismissed: ["p1"], inLibrary: ["p1", "p2"]).map(\.publicationId), ["p2"])

        let discover = try decode(RecommendationList<DiscoverBook>.self, """
        {"items":[{"hardcoverId":377309,"title":"Hound","author":"A","year":1901,"cover":"https://img.example.invalid/c.jpg",
                   "rating":4.12758945386064,"tags":["Mystery"],"source":"want-to-read","rank":1,"reason":"admired classic mystery"},
                  {"hardcoverId":5,"title":"B","source":"want-to-read","rank":2}]}
        """)
        let items = ShelfLogic.discover(discover.items ?? [], dismissed: [])
        XCTAssertEqual(ShelfLogic.discoverSubtitle(items[0]), "Admired classic mystery")
        XCTAssertEqual(ShelfLogic.discoverSubtitle(items[1]), "On your Want to Read list")
        XCTAssertEqual(ShelfLogic.rating(items[0].rating), "4.1")
        XCTAssertNil(ShelfLogic.rating(0))
        XCTAssertEqual(ShelfLogic.discover(items, dismissed: [377309]).map(\.hardcoverId), [5])
    }

    // MARK: Get it

    func testGetRequestStates() throws {
        let choose = try decode(GetRequest.self, """
        {"id":"g1","title":"Hyperion","author":"Dan Simmons","status":"choose","pick":null,
         "candidates":[{"id":"c1","title":"Hyperion [MOBI]","format":"mobi","seeders":900},
                       {"id":"c2","title":"Hyperion","format":"epub","size":"7.0 MiB","seeders":12,"language":"ENG","freeleech":true,"vip":true},
                       {"id":"c3","title":"Hyperion (2)","format":"EPUB","seeders":40}],
         "createdAt":"2026-12-20T18:22:25Z"}
        """)
        XCTAssertEqual(GetLogic.phase(choose), .choose)
        XCTAssertTrue(GetLogic.open(choose))
        XCTAssertFalse(GetLogic.inFlight(choose))
        XCTAssertTrue(GetLogic.cancellable(choose))
        XCTAssertEqual(GetLogic.sorted(choose.candidates ?? []).map(\.id), ["c3", "c2", "c1"], "EPUB first, then seeders")
        XCTAssertEqual(GetLogic.facts(choose.candidates![1]), "EPUB · 7.0 MiB · ENG")

        var sent = choose
        sent.status = "sent"
        XCTAssertTrue(GetLogic.inFlight(sent))
        XCTAssertTrue(GetLogic.indeterminate(sent), "no percentage exists for a seedbox download")
        XCTAssertFalse(GetLogic.cancellable(sent), "a grabbed release can't be called off")
        XCTAssertNotNil(GetLogic.explanation(sent))

        var failed = choose
        failed.status = "failed"
        failed.error = "search failed: Process exited with status 2: not an allowed action"
        XCTAssertEqual(GetLogic.explanation(failed), "Search failed")
        XCTAssertFalse(GetLogic.open(failed))

        var done = choose
        done.status = "available"
        done.publicationId = "p9"
        XCTAssertEqual(GetLogic.headline(done), "In your library")
        XCTAssertFalse(GetLogic.inFlight(done))
        for s in ["searching", "adding", "ingesting"] {
            var r = choose
            r.status = s
            XCTAssertTrue(GetLogic.inFlight(r), s)
        }
        var odd = choose
        odd.status = "paused"
        XCTAssertEqual(GetLogic.phase(odd), .unknown)
        XCTAssertEqual(GetLogic.headline(odd), "Paused")
    }

    func testSeveralGetRequests() {
        func req(_ id: String, _ status: String, _ book: Int?, title: String = "T", at: String = "2026-12-24T10:00:00Z") -> GetRequest {
            GetRequest(id: id, title: title, hardcoverId: book, status: status, createdAt: at)
        }
        let now = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!

        // Two books side by side; the same request updates in place.
        var list = GetLogic.adding(req("a", "choose", 1), to: [])
        list = GetLogic.adding(req("b", "choose", 2), to: list)
        XCTAssertEqual(list.map(\.id), ["b", "a"])
        list = GetLogic.adding(req("a", "sent", 1), to: list)
        XCTAssertEqual(list.map(\.status), ["choose", "sent"])
        // A new search replaces a finished or unpicked one for the same book, never one on its way.
        list = GetLogic.adding(req("c", "choose", 2), to: list)
        XCTAssertEqual(list.map(\.id), ["c", "a"])
        list = GetLogic.adding(req("d", "choose", 1), to: list)
        XCTAssertEqual(list.map(\.id), ["d", "c", "a"])

        // From the server: finished ones, old unpicked searches and repeats are left out.
        let server = [req("1", "sent", 1, at: "2026-12-22T10:00:00Z"), req("2", "choose", 2, at: "2026-12-22T10:00:00Z"),
                      req("3", "choose", 3, at: "2026-12-24T09:00:00Z"), req("4", "choose", 3, at: "2026-12-24T08:00:00Z"),
                      req("5", "available", 4)]
        XCTAssertEqual(GetLogic.current(server, now: now).map(\.id), ["3", "1"])

        XCTAssertEqual(GetLogic.ordered([req("x", "available", 1), req("y", "sent", 2), req("z", "choose", 3)]).map(\.id), ["z", "y", "x"])

        XCTAssertTrue(GetLogic.isFor(req("a", "sent", nil, title: "Dune"), hardcoverId: 5, title: "dune"), "by title without a number")
        XCTAssertFalse(GetLogic.isFor(req("a", "sent", 4, title: "Dune"), hardcoverId: 5, title: "Dune"))

        let two = GetLogic.summary([req("a", "sent", 1, title: "Dune"), req("b", "ingesting", 2, title: "Emma")])
        XCTAssertEqual(two.title, "2 books on the way")
        XCTAssertEqual(two.detail, "Dune, Emma")
        let mixed = GetLogic.summary([req("a", "sent", 1), req("b", "choose", 2), req("c", "available", 3), req("d", "failed", 4)])
        XCTAssertEqual(mixed.title, "1 book on the way")
        XCTAssertEqual(mixed.detail, "1 to choose · 1 arrived · 1 not found or failed")
    }

    func testContinueReadingShelf() {
        func book(_ id: String, _ progress: Double?, read: String?, finished: Bool? = nil) -> Publication {
            Publication(id: id, title: id, activeRevisionId: "r", totalProgression: progress, lastReadAt: read, finished: finished)
        }
        let books = [
            book("new", nil, read: nil),
            book("old", 0.3, read: "2026-12-01T10:00:00Z"),
            book("recent", 0.6, read: "2026-12-20T10:00:00Z"),
            book("done", 1, read: "2026-12-21T10:00:00Z", finished: true),
            book("unknown", 0.1, read: nil),
        ]
        XCTAssertEqual(ShelfLogic.reading(books).map(\.id), ["recent", "old", "unknown"],
                       "started, unfinished books, the last one read first")
        XCTAssertEqual(ShelfLogic.progressLabel(books[2]), "60% read")
        XCTAssertEqual(ShelfLogic.progressLabel(book("tiny", 0.001, read: nil)), "1% read", "a started book never shows 0%")
        XCTAssertNil(ShelfLogic.progressLabel(books[0]))
    }

    func testDiscoverFilters() {
        func b(_ id: Int, _ title: String, _ source: String, _ tags: [String], author: String? = nil) -> DiscoverBook {
            DiscoverBook(hardcoverId: id, title: title, author: author, tags: tags, source: source)
        }
        let pool = [
            b(1, "Glass Lantern", "want-to-read", ["Fantasy", "Slow Burn"], author: "Ilse Marrow"),
            b(2, "Harbour", "similar", ["fantasy", "Literary"]),
            b(3, "Cartographer", "similar", ["Literary"]),
            b(4, "Ashes", "genre-new", ["Horror"]),
        ]
        XCTAssertEqual(DiscoverFilter.apply(pool, source: "similar", tag: nil, query: "").map(\.hardcoverId), [2, 3])
        XCTAssertEqual(DiscoverFilter.apply(pool, source: nil, tag: "FANTASY", query: "").map(\.hardcoverId), [1, 2],
                       "tags match whatever their case")
        XCTAssertEqual(DiscoverFilter.apply(pool, source: nil, tag: nil, query: "marrow").map(\.hardcoverId), [1], "search covers the author")
        XCTAssertEqual(DiscoverFilter.topTags(pool), ["Fantasy", "Literary"], "shared tags only, the most common first")
        XCTAssertEqual(DiscoverFilter.sources(pool), [.wantToRead, .similar, .genreNew])
    }

    func testWarnsBeforeDownloadingACopyBooksCannotOpen() {
        func copy(_ format: String?) -> GetCandidate { GetCandidate(id: "1", title: "T", format: format) }
        for fine in ["epub", "EPUB", "epub, mobi", nil, ""] { XCTAssertNil(GetLogic.formatWarning(copy(fine)), fine ?? "none") }
        XCTAssertEqual(GetLogic.formatWarning(copy("pdf"))?.hasPrefix("This copy is PDF."), true)
        XCTAssertEqual(GetLogic.formatWarning(copy("azw3 mobi"))?.hasPrefix("This copy is AZW3/MOBI."), true)
    }

    func testSelectionLooksLikeName() {
        for name in ["Wren", "Wren Halloway", "Dr. Brandt", "M. Poirot", "Catherine of Aragon", "“Wren”"] {
            XCTAssertTrue(WhoLogic.looksLikeName(name), name)
        }
        for notName in [
            "", "   ", "wren", "the map", "The", "She", "When", "I",
            "The map was still warm", "She walked away", "Outside, the bells began",
            "Wren walked to the harbour", "First line\nSecond line",
            "One Two Three Four Five Six Seven",
        ] {
            XCTAssertFalse(WhoLogic.looksLikeName(notName), notName)
        }
    }

    func testYouMightLikeByIdea() throws {
        let list = try decode(RecommendationList<DiscoverBook>.self, """
        {"items":[{"hardcoverId":1,"title":"A","source":"ai","rank":1,"lane":"close","reason":"r"},
                  {"hardcoverId":2,"title":"B","source":"ai","rank":2,"lane":"sideways","idea":"work as a way of life"},
                  {"hardcoverId":3,"title":"C","source":"ai","rank":3,"lane":"new","idea":"Ice"},
                  {"hardcoverId":4,"title":"D","source":"ai","rank":4,"lane":"sideways","idea":"Letters"},
                  {"hardcoverId":5,"title":"E","source":"ai","rank":5,"lane":"sideways","idea":"Work as a way of life "},
                  {"hardcoverId":6,"title":"F","source":"ai","rank":6,"lane":"new"},
                  {"hardcoverId":7,"title":"G","source":"ai","rank":7,"lane":"beyond"},
                  {"hardcoverId":8,"title":"H","source":"ai","rank":8,"lane":"sideways"},
                  {"hardcoverId":9,"title":"I","source":"similar","rank":9}]}
        """).items ?? []
        let sections = try XCTUnwrap(DiscoverSection.sections(list))
        XCTAssertEqual(sections.map(\.title), ["Closest to What You Love", "Work as a way of life", "Letters", "Somewhere New", "More Picks"])
        XCTAssertEqual(sections.map { $0.groups.map { $0.books.map(\.hardcoverId) } }, [[[1]], [[2, 5]], [[4]], [[6], [3]], [[7, 8, 9]]],
                       "each book once, and none is lost")
        XCTAssertEqual(sections[3].groups.map(\.idea), [nil, "Ice"])
        XCTAssertEqual(Set(sections.map(\.id)).count, sections.count)
        XCTAssertEqual(ShelfLogic.discoverShelfLine(list[1]), "Work as a way of life", "the idea fits under a cover")
        XCTAssertEqual(ShelfLogic.discoverShelfLine(list[0]), "R")
    }

    func testAnOlderServersPicksStayOneList() throws {
        let list = try decode(RecommendationList<DiscoverBook>.self, #"{"items":[{"hardcoverId":1,"title":"A","rank":1,"reason":"quiet"}]}"#).items ?? []
        XCTAssertNil(list.first?.lane)
        XCTAssertNil(list.first?.idea)
        XCTAssertNil(DiscoverSection.sections(list))
        XCTAssertNil(DiscoverSection.sections([]))
        // And what this version saves, an older copy of the shelf can read back.
        XCTAssertEqual(try JSONDecoder().decode([DiscoverBook].self, from: JSONEncoder().encode(list)), list)
    }

    /// Closed again at its cover, a book is at 0 and still begun: its tools go by that place.
    func testABookClosedAtItsCoverIsBegun() {
        func book(_ progress: Double?, finished: Bool? = nil) -> Publication {
            Publication(id: "b", title: "T", activeRevisionId: "r", totalProgression: progress, finished: finished)
        }
        XCTAssertFalse(ShelfLogic.isBegun(book(nil)))
        XCTAssertTrue(ShelfLogic.isBegun(book(0)))
        XCTAssertTrue(BeforeLogic.offered(book(0)), "and what kind of read it is stays")
        XCTAssertTrue(ShelfLogic.isBegun(book(nil, finished: true)))
    }
}
