import XCTest
@testable import Novelette
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class BookDiscoveryTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    // MARK: - Find in Book & Search Inside Books

    func testDecodesFindWithFullAndMissingFields() throws {
        let full = try decode(BookFindResponse.self, """
        {
          "query": "warm map",
          "mode": "semantic",
          "booksSearched": 3,
          "results": [
            {
              "publicationId": "b-1",
              "title": "Notes from a Lighthouse",
              "position": 0,
              "sectionLabel": "Part 1",
              "snippet": "The map was still warm when Wren unrolled it.",
              "sentence": "The map was still warm when Wren unrolled it.",
              "score": 0.93,
              "match": "semantic",
              "locator": {
                "revisionId": "r1",
                "resourceId": "res-0",
                "href": "ch0.xhtml",
                "position": 0,
                "progression": 0.1,
                "totalProgression": 0.04,
                "before": "Table. ",
                "highlight": "The map was still warm",
                "after": " when Wren unrolled it."
              }
            }
          ],
          "index": {"indexed": 2, "total": 5}
        }
        """)
        XCTAssertEqual(full.mode, "semantic")
        XCTAssertEqual(full.booksSearched, 3)
        XCTAssertEqual(full.results?.count, 1)
        XCTAssertEqual(full.results?[0].locator?.resourceId, "res-0")
        XCTAssertTrue(FindLogic.isIndexBuilding(full.index))

        let minimal = try decode(BookFindResponse.self, """
        {"results": [{"snippet": "A single line."}], "index": null}
        """)
        XCTAssertEqual(minimal.results?.first?.snippet, "A single line.")
        XCTAssertNil(minimal.results?.first?.locator)
        XCTAssertFalse(FindLogic.isIndexBuilding(minimal.index))
        XCTAssertFalse(FindLogic.isIndexBuilding(BookFindIndex(indexed: 4, total: 4)))
    }

    func testSnippetEmphasisRanges() {
        let snippet = "…The map  was\nstill warm when Wren unrolled it across the table…"
        let sentence = "The map was still warm when Wren unrolled it"
        let ranges = FindLogic.emphasisRanges(in: snippet, sentence: sentence, highlight: nil)
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual(String(snippet[ranges[0]]), "The map  was\nstill warm when Wren unrolled it")

        // Falls back to locator.highlight when sentence is absent or doesn't match.
        let fallback = FindLogic.emphasisRanges(
            in: "In the grey light the pruned orchard looked like charcoal.",
            sentence: "Completely different sentence.",
            highlight: "…pruned orchard looked like…"
        )
        XCTAssertEqual(fallback.count, 1)
        XCTAssertEqual(String("In the grey light the pruned orchard looked like charcoal."[fallback[0]]), "pruned orchard looked like")

        // Partial overlap at ellipsis boundary when sentence was clipped in snippet.
        let clipped = "…Wren unrolled it across the counting-house table."
        let fullSentence = "The map was still warm when Wren unrolled it across the counting-house table."
        let partial = FindLogic.emphasisRanges(in: clipped, sentence: fullSentence, highlight: nil)
        XCTAssertEqual(partial.count, 1)
        XCTAssertTrue(String(clipped[partial[0]]).contains("Wren unrolled it"))

        XCTAssertTrue(FindLogic.emphasisRanges(in: "Hello world", sentence: "Missing", highlight: nil).isEmpty)
        XCTAssertTrue(FindLogic.emphasisRanges(in: "", sentence: "Hello", highlight: nil).isEmpty)
    }

    func testGroupedByBookPreservesOrder() {
        let results = [
            BookFindResult(publicationId: "b-2", title: "Book Two", snippet: "s1"),
            BookFindResult(publicationId: "b-1", title: "Book One", snippet: "s2"),
            BookFindResult(publicationId: "b-2", title: "Book Two", snippet: "s3"),
        ]
        let groups = FindLogic.groupedByBook(results)
        XCTAssertEqual(groups.map(\.publicationId), ["b-2", "b-1"])
        XCTAssertEqual(groups[0].results.map(\.snippet), ["s1", "s3"])
        XCTAssertEqual(groups[1].results.map(\.snippet), ["s2"])
    }

    func testPlainTextExtractionAndLocalSearchLimit() {
        let html = "<style>p { color: red; }</style><h2>Part 1</h2><p>The lantern flickered in the <em>harbour</em> fog.</p><p>Coffee &amp; warm bread waited.</p>"
        let plain = FindLogic.plainText(from: html)
        XCTAssertEqual(plain, "Part 1 The lantern flickered in the harbour fog. Coffee & warm bread waited.")

        func section(_ pos: Int, _ id: String, _ title: String, _ body: String) -> PublicationReadingOrderItem {
            PublicationReadingOrderItem(
                position: pos,
                resource: PublicationResource(id: id, href: "\(id).xhtml", contentHtml: body, textLength: body.count),
                navigationTitle: title
            )
        }
        let items = [
            section(0, "res-0", "Part 1", "<p>Wren carried the lantern along the quay.</p>"),
            section(1, "res-1", "Part 2", "<p>The lantern went out early. Later the lantern was relit near the secret vault.</p>"),
            section(2, "res-2", "Part 3", "<p>In the final chapter the lantern reveals the treasure.</p>"),
        ]
        let midBook = Publication(id: "b-1", title: "Lighthouse", activeRevisionId: "r1", totalProgression: 0.4, finished: false)
        let loc = PublicationLocator(revisionId: "r1", resourceId: "res-1", href: "res-1.xhtml", progression: 0.35)
        let localBook = FindLogic.LocalBook(
            publicationId: "b-1",
            title: "Lighthouse",
            revisionId: "r1",
            items: items,
            book: midBook,
            locator: loc,
            sectionPosition: 1
        )

        let hits = FindLogic.searchLocal(query: "lantern", books: [localBook], singleBook: true)
        XCTAssertEqual(hits?.booksSearched, 1)
        // Matches Part 1 and early Part 2, never the unread end of Part 2 or Part 3.
        XCTAssertEqual(hits?.results.map(\.position), [0, 1])
        XCTAssertEqual(hits?.results.first?.match, "plain")
        XCTAssertEqual(hits?.results.first?.locator?.highlight, "lantern")
        XCTAssertFalse(hits?.results.contains(where: { $0.snippet.contains("treasure") || $0.snippet.contains("vault") }) ?? true)

        // Finished book searches all sections.
        var finished = localBook
        finished.book?.finished = true
        let allHits = FindLogic.searchLocal(query: "lantern", books: [finished], singleBook: true)
        XCTAssertEqual(allHits?.results.map(\.position), [0, 1, 1, 2])

        // Unstarted book returns no matches.
        var unread = localBook
        unread.book = Publication(id: "b-1", title: "Lighthouse", activeRevisionId: "r1", totalProgression: nil, finished: false)
        unread.locator = nil
        unread.sectionPosition = nil
        let none = FindLogic.searchLocal(query: "lantern", books: [unread], singleBook: true)
        XCTAssertEqual(none?.results.isEmpty, true)
    }

    func testLocalSearchStopsAtTheReadersPlace() {
        // A long section: a page is read past its top, not a twentieth of the section.
        let html = "<p>" + (0..<2000).map { "word\($0)x" }.joined(separator: " ") + "</p>"
        let length = FindLogic.plainText(from: html).count
        let items = [PublicationReadingOrderItem(position: 0, resource: PublicationResource(id: "a", href: "a", contentHtml: "<p>lantern</p>", textLength: 7)),
                     PublicationReadingOrderItem(position: 1, resource: PublicationResource(id: "b", href: "b", contentHtml: html, textLength: length * 10))]
        func reach(_ place: PublicationLocator?, section: Int? = nil, total: Double? = nil) -> FindLogic.LocalReach {
            FindLogic.localReach(book: Publication(id: "x", title: "X", activeRevisionId: "r", totalProgression: total), locator: place,
                                 sectionPosition: section, in: items, revisionId: "r")
        }
        guard case .upTo(1, let limit?) = reach(PublicationLocator(revisionId: "r", resourceId: "b", progression: 0.5)) else { return XCTFail("a limit") }
        XCTAssertEqual(limit, 0.5 + 1200 / Double(length * 10), accuracy: 0.0001)
        XCTAssertEqual(reach(nil, section: 1), .upTo(position: 1, maxProgression: 0), "how far into it isn't known")
        XCTAssertEqual(reach(PublicationLocator(revisionId: "r", resourceId: "b")), .upTo(position: 1, maxProgression: reachStart(length * 10)))
        XCTAssertEqual(reach(nil), .none)
        let book = FindLogic.LocalBook(publicationId: "x", title: "X", revisionId: "r", items: items, sectionPosition: 1)
        XCTAssertEqual(FindLogic.searchLocal(query: "lantern", books: [book], singleBook: true)?.results.count, 1, "the section before it")
        XCTAssertEqual(FindLogic.searchLocal(query: "word1x", books: [book], singleBook: true)?.results.count, 0)
    }

    private func reachStart(_ length: Int) -> Double { min(0.05, 1200 / Double(length)) }

    // MARK: - Character Connections (Relations)

    func testDecodesRelationsAndHandlesMissingFields() throws {
        let full = try decode(PublicationRelations.self, """
        {
          "publicationId": "b-1",
          "upto": 2,
          "requestedUpto": 3,
          "nodes": [
            {"name": "Karst", "description": "Guard", "firstAppearance": {"position": 0, "label": "Part 1"}},
            {"name": "Guyen"}
          ],
          "edges": [
            {"a": "Karst", "b": "Guyen", "kind": "works-for", "label": "bodyguard", "directed": true, "since": {"position": 1, "label": "Part 2"}}
          ]
        }
        """)
        XCTAssertEqual(full.upto, 2)
        XCTAssertEqual(full.nodes?.count, 2)
        XCTAssertEqual(full.edges?.first?.directed, true)

        let sparse = try decode(PublicationRelations.self, """
        {"upto": -1, "nodes": null, "edges": null}
        """)
        XCTAssertEqual(sparse.upto, -1)
        XCTAssertFalse(RelationsLogic.hasConnections(for: "Karst", in: sparse))
    }

    func testDirectedEdgesAndMergingAndStableOrder() {
        let relations = PublicationRelations(
            publicationId: "b-1",
            upto: 3,
            nodes: [
                .init(name: "Karst"),
                .init(name: "Guyen"),
                .init(name: "Mira"),
                .init(name: "Orin"),
                .init(name: "Sera"),
                .init(name: "Talen"),
                .init(name: "Vex"),
                .init(name: "Yara"),
                .init(name: "Zane"),
            ],
            edges: [
                // Directed works-for: Karst -> Guyen
                .init(a: "Karst", b: "Guyen", kind: "works-for", label: "bodyguard", directed: true, since: .init(position: 0, label: "Part 1")),
                // Multiple edges of same kind between Karst and Guyen should merge
                .init(a: "Karst", b: "Guyen", kind: "works-for", label: "courier", directed: true, since: .init(position: 2, label: "Part 3")),
                // Different kind between Karst and Guyen
                .init(a: "Karst", b: "Guyen", kind: "ally", label: "trusted", directed: false, since: .init(position: 1, label: nil)),
                // All kinds to verify stable order + unknown -> other
                .init(a: "Karst", b: "Mira", kind: "family", label: "sister", directed: false),
                .init(a: "Karst", b: "Orin", kind: "romance", label: "betrothed", directed: false),
                .init(a: "Sera", b: "Karst", kind: "mentor", label: "swordmaster", directed: true),
                .init(a: "Karst", b: "Talen", kind: "rival", label: "competitor", directed: false),
                .init(a: "Karst", b: "Vex", kind: "enemy", label: "sworn foe", directed: false),
                .init(a: "Karst", b: "Yara", kind: "custom-unknown-kind", label: "neighbour", directed: false),
                .init(a: "Karst", b: "Zane", kind: "ally", label: "friend", directed: false),
            ]
        )

        let karstGroups = RelationsLogic.groups(for: "Karst", in: relations) { pos in
            pos == 1 ? "Chapter Two" : nil
        }
        XCTAssertEqual(
            karstGroups.map(\.kind),
            [.family, .romance, .ally, .mentor, .worksFor, .rival, .enemy, .other]
        )
        XCTAssertEqual(karstGroups.map(\.title), [
            "Family", "Romance", "Allies", "Mentors", "Works for", "Rivals", "Enemies", "Other",
        ])

        let worksForEntry = karstGroups.first { $0.kind == .worksFor }?.entries.first
        XCTAssertEqual(worksForEntry?.name, "Guyen")
        XCTAssertEqual(worksForEntry?.sinceText, "since Part 1")
        XCTAssertTrue(worksForEntry?.detail?.contains("works for Guyen") == true)
        XCTAssertTrue(worksForEntry?.detail?.contains("bodyguard") == true)
        XCTAssertTrue(worksForEntry?.detail?.contains("courier") == true)

        let allyGuyen = karstGroups.first { $0.kind == .ally }?.entries.first { $0.name == "Guyen" }
        XCTAssertEqual(allyGuyen?.sinceText, "since Chapter Two")

        // Check reverse direction on Guyen
        let guyenGroups = RelationsLogic.groups(for: "Guyen", in: relations)
        let guyenWorksFor = guyenGroups.first { $0.kind == .worksFor }?.entries.first
        XCTAssertEqual(guyenWorksFor?.name, "Karst")
        XCTAssertTrue(guyenWorksFor?.detail?.contains("Karst works for them") == true)

        // Neighbours ranked by total edge count descending then name ascending, max 8
        let neighbours = RelationsLogic.topNeighbours(for: "Karst", in: relations, limit: 8)
        XCTAssertEqual(neighbours.count, 8)
        XCTAssertEqual(neighbours.first?.name, "Guyen")
        XCTAssertEqual(neighbours.first?.edgeCount, 3)
        XCTAssertEqual(neighbours.first?.kinds, [.ally, .worksFor])
        // Remaining 7 single-edge neighbours sorted alphabetically: Mira, Orin, Sera, Talen, Vex, Yara (Zane is 9th and trimmed? Wait: 1 + 7 = 8 total!)
        XCTAssertEqual(neighbours.dropFirst().map(\.name), ["Mira", "Orin", "Sera", "Talen", "Vex", "Yara", "Zane"].prefix(7).map { $0 })
    }

    func testGraphLayoutHasNoOverlapsAcrossWidths() {
        for width in [310.0, 350.0, 400.0, 420.0] {
            for count in 1...8 {
                let height = ConnectionsGraphLayout.recommendedHeight(for: count)
                let placement = ConnectionsGraphLayout.layout(count: count, width: width, height: height)
                let center = placement.centerRect
                for i in 0..<count {
                    let r = placement.nodeRect(at: i)
                    XCTAssertGreaterThanOrEqual(r.minX, 0, "w=\(width) c=\(count) i=\(i)")
                    XCTAssertLessThanOrEqual(r.maxX, width, "w=\(width) c=\(count) i=\(i)")
                    XCTAssertGreaterThanOrEqual(r.minY, 0, "w=\(width) c=\(count) i=\(i)")
                    XCTAssertLessThanOrEqual(r.maxY, height, "w=\(width) c=\(count) i=\(i)")
                    XCTAssertFalse(r.intersects(center), "node \(i) overlaps center at w=\(width) c=\(count)")
                    for j in (i + 1)..<count {
                        XCTAssertFalse(r.intersects(placement.nodeRect(at: j)), "node \(i) overlaps \(j) at w=\(width) c=\(count)")
                    }
                }
            }
        }
    }

    // MARK: - Pick by Mood

    func testDecodesMoodPickAndHoursText() throws {
        let resp = try decode(MoodPickResponse.self, """
        {
          "mood": "Cosy and warm",
          "items": [
            {"publicationId": "b-1", "title": "Notes", "estHours": 3.2, "reason": "warm letters"}
          ],
          "pending": true,
          "fallback": null
        }
        """)
        XCTAssertEqual(resp.pending, true)
        XCTAssertEqual(resp.items?.first?.publicationId, "b-1")

        XCTAssertEqual(MoodLogic.hoursText(3.0), "about 3 hours")
        XCTAssertEqual(MoodLogic.hoursText(2.8), "about 3 hours")
        XCTAssertEqual(MoodLogic.hoursText(1.1), "about 1 hour")
        XCTAssertEqual(MoodLogic.hoursText(0.4), "under an hour")
        XCTAssertNil(MoodLogic.hoursText(0))
        XCTAssertNil(MoodLogic.hoursText(nil))
        XCTAssertEqual(MoodLogic.presets.count, 6)
    }

    func testMoodPollingStateTransitions() {
        var state = MoodState()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.shouldPoll)

        state.beginFetch(mood: "Dark and tense")
        XCTAssertEqual(state.phase, .loading)

        let quick = MoodPickItem(publicationId: "b-1", title: "Notes", estHours: 3.0)
        state.apply(MoodPickResponse(mood: "Dark and tense", items: [quick], pending: true), for: "Dark and tense")
        XCTAssertEqual(state.phase, .pending)
        XCTAssertTrue(state.shouldPoll)

        // Stale response for another mood must be ignored.
        state.apply(MoodPickResponse(mood: "Old mood", items: [], pending: false), for: "Old mood")
        XCTAssertTrue(state.shouldPoll)
        XCTAssertEqual(state.items.count, 1)

        // Transient poll failure while quick items exist keeps them and stays pending.
        state.applyFailure("Can't reach the server.", for: "Dark and tense")
        XCTAssertEqual(state.items.count, 1)
        XCTAssertEqual(state.phase, .pending)

        // Final picks arrive.
        let finalPick = MoodPickItem(publicationId: "b-2", title: "Orchard", estHours: 2.0, reason: "tense winter")
        state.apply(MoodPickResponse(mood: "Dark and tense", items: [finalPick], model: "qwen3:8b", pending: false), for: "Dark and tense")
        XCTAssertEqual(state.phase, .ready)
        XCTAssertFalse(state.shouldPoll)
        XCTAssertEqual(state.items.map(\.publicationId), ["b-2"])

        // Limited state.
        state.beginFetch(mood: "Cosy")
        state.apply(MoodPickResponse(mood: "Cosy", items: [], pending: false, limited: true, error: "Limit reached"), for: "Cosy")
        XCTAssertEqual(state.phase, .limited)
        XCTAssertFalse(state.shouldPoll)
    }

    // MARK: - Year in Books (Wrapped)

    func testDecodesWrappedWithMissingAndFullFields() throws {
        let full = try decode(WrappedResponse.self, """
        {
          "period": {"key": "2026", "kind": "year", "from": "2026-01-01", "to": "2026-12-31"},
          "booksFinished": [
            {"publicationId": "b-1", "title": "Notes", "author": "Ada", "pages": 420, "startedAt": "2026-08-01T00:00:00Z", "finishedAt": "2026-08-04T00:00:00Z"}
          ],
          "pagesOrChars": {"chars": 850000, "pages": 1840, "pagesEstimated": true},
          "hoursRead": 18.5,
          "readingDays": 34,
          "longestStreak": {"days": 9, "from": "2026-08-01", "to": "2026-08-09"},
          "busiestMonth": {"month": "2026-08", "readingDays": 15, "booksFinished": 1},
          "topAuthors": [{"name": "Ada", "count": 1}],
          "longestBook": {"publicationId": "b-1", "title": "Notes", "author": "Ada", "pages": 420},
          "fastestFinish": {"publicationId": "b-1", "title": "Notes", "author": "Ada", "startedAt": "2026-08-01T00:00:00Z", "finishedAt": "2026-08-04T00:00:00Z"},
          "summary": {"status": "done", "text": "A great year."}
        }
        """)
        XCTAssertTrue(WrappedLogic.hasFinishedBooks(full))
        XCTAssertEqual(WrappedLogic.hoursText(full.hoursRead), "19 hrs")
        XCTAssertEqual(WrappedLogic.hoursText(2.4), "2.4 hrs")
        XCTAssertEqual(WrappedLogic.hoursText(0.5), "30 min")
        XCTAssertEqual(WrappedLogic.daysText(full.readingDays), "34 days")
        XCTAssertEqual(WrappedLogic.daysText(1), "1 day")
        XCTAssertEqual(WrappedLogic.pagesStat(full.pagesOrChars)?.value, "~1,840")
        XCTAssertEqual(WrappedLogic.pagesStat(full.pagesOrChars)?.label, "Est. Pages")
        XCTAssertEqual(WrappedLogic.monthName(full.busiestMonth?.month), "August")
        XCTAssertEqual(WrappedLogic.longestSubtitle(full.longestBook!), "Ada · 420 pages")
        XCTAssertEqual(WrappedLogic.fastestSubtitle(full.fastestFinish!), "Ada · 3 days")
        XCTAssertEqual(WrappedLogic.summaryDisplay(full.summary), .done("A great year."))

        let sparse = try decode(WrappedResponse.self, """
        {"booksFinished": null, "hoursRead": null, "summary": {"status": "pending", "text": null}}
        """)
        XCTAssertFalse(WrappedLogic.hasFinishedBooks(sparse))
        XCTAssertNil(WrappedLogic.hoursText(sparse.hoursRead))
        XCTAssertEqual(WrappedLogic.summaryDisplay(sparse.summary), .pending)
        XCTAssertEqual(WrappedLogic.summaryDisplay(WrappedResponse.Summary(status: "done", text: "   ")), .hidden)
        XCTAssertEqual(WrappedLogic.summaryDisplay(WrappedResponse.Summary(status: "ready", text: "A year.")), .done("A year."))
        XCTAssertEqual(WrappedLogic.summaryDisplay(WrappedResponse.Summary(status: "off", text: nil)), .hidden)
        XCTAssertEqual(WrappedLogic.formatInt(12450), "12,450")
        XCTAssertEqual(WrappedLogic.dayRange(from: "2026-08-10", to: "2026-08-18"), "10–18 Aug")
        XCTAssertEqual(WrappedLogic.dayRange(from: "2026-08-28", to: "2026-09-03"), "28 Aug – 3 Sep")
        XCTAssertEqual(WrappedLogic.dayRange(from: "2026-08-10", to: nil), "10 Aug")
        XCTAssertNil(WrappedLogic.dayRange(from: "soon", to: nil))
    }
}
