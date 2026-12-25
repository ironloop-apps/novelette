import XCTest
@testable import Novelette
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The server's AI book tools: decoding the wire shapes and the app's rules around them.
final class BookRecapsTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func testDecodesPreviouslyBothSources() throws {
        let stitched = try decode(PublicationPreviously.self, """
        {"publicationId":"b1","before":4,"requestedBefore":9,"available":true,"source":"previously_on",
         "text":"The keeper found the letters.","model":"qwen3:30b-a3b-instruct-2507-q4_K_M",
         "generatedAt":"2026-12-20T06:02:47.582239737Z",
         "sections":[{"position":2,"label":"Part 3","recap":"One."},{"position":3,"recap":"Two."}]}
        """)
        XCTAssertEqual(stitched.before, 4)
        XCTAssertTrue(RecapLogic.hasContent(stitched))
        // A stitched paragraph is shown on its own, not the raw recaps it came from.
        XCTAssertEqual(RecapLogic.blocks(stitched).map(\.text), ["The keeper found the letters."])

        var raw = stitched
        raw.source = "recaps"
        let blocks = RecapLogic.blocks(raw)
        XCTAssertEqual(blocks.map(\.text), ["One.", "Two."])
        XCTAssertEqual(blocks.map(\.label), ["Part 3", nil])
    }

    func testEmptyPreviouslyHasNoContent() throws {
        let none = try decode(PublicationPreviously.self, """
        {"publicationId":"b1","before":0,"requestedBefore":3,"available":false,"source":"none","text":"","sections":[]}
        """)
        XCTAssertFalse(RecapLogic.hasContent(none))
        XCTAssertEqual(RecapLogic.previouslyState(none, error: nil, loading: false), .nothingRead)
        var later = none
        later.before = 5
        XCTAssertEqual(RecapLogic.previouslyState(later, error: nil, loading: false), .notYet)
        // available but blank text is still nothing to show
        later.available = true
        XCTAssertFalse(RecapLogic.hasContent(later))
    }

    func testDecodesWhoAndSearches() throws {
        let who = try decode(PublicationWho.self, """
        {"publicationId":"b1","upto":2,"requestedUpto":2,"items":[
          {"name":"Maren Holt","description":"The keeper who writes the letters.","firstAppearance":{"position":0,"label":"Part 1"},"mentions":3},
          {"name":"Gull Rock","description":"The lighthouse Maren keeps.","firstAppearance":{"position":0},"mentions":1},
          {"name":"Éloise","description":"A ferry captain.","firstAppearance":{"position":1,"label":"Part 2"},"mentions":2}]}
        """)
        let items = who.items ?? []
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(RecapLogic.whoState(who, error: nil, loading: false), .ready)
        // Name matches come before description matches; case and accents don't matter.
        XCTAssertEqual(RecapLogic.filter(items, query: "maren").map(\.name), ["Maren Holt", "Gull Rock"])
        XCTAssertEqual(RecapLogic.filter(items, query: "eloise").map(\.name), ["Éloise"])
        XCTAssertEqual(RecapLogic.filter(items, query: "  ").count, 3)
        XCTAssertTrue(RecapLogic.filter(items, query: "zzz").isEmpty)

        XCTAssertEqual(RecapLogic.appearanceLine(items[0]) { _ in nil }, "First in Part 1")
        // No label from the server: the app's own name for the section; one mention says nothing extra.
        XCTAssertEqual(RecapLogic.appearanceLine(items[1]) { $0 == 0 ? "Opening" : nil }, "First in Opening")
    }

    func testWhoStates() throws {
        let nothing = try decode(PublicationWho.self, #"{"publicationId":"b1","upto":-1,"requestedUpto":-1,"items":[]}"#)
        XCTAssertEqual(RecapLogic.whoState(nothing, error: nil, loading: false), .nothingRead)
        let notYet = try decode(PublicationWho.self, #"{"publicationId":"b1","upto":4,"items":[]}"#)
        XCTAssertEqual(RecapLogic.whoState(notYet, error: nil, loading: false), .notYet)
        XCTAssertEqual(RecapLogic.whoState(nil, error: .network("down"), loading: false), .offline)
        XCTAssertEqual(RecapLogic.whoState(nil, error: .status(500), loading: false), .failed)
        XCTAssertEqual(RecapLogic.whoState(nil, error: nil, loading: true), .loading)
        // Data already in hand stays usable while a refresh runs.
        let ready = try decode(PublicationWho.self, #"{"upto":1,"items":[{"name":"A","description":"b"}]}"#)
        XCTAssertEqual(RecapLogic.whoState(ready, error: nil, loading: true), .ready)
        XCTAssertNil(AIEntryState.ready.subtitle(names: true))
        XCTAssertEqual(AIEntryState.notYet.subtitle(names: true), "Not written yet")
        // Every line fits a narrow menu on one line.
        for state in [AIEntryState.loading, .notYet, .nothingRead, .offline, .failed] {
            XCTAssertLessThanOrEqual(state.subtitle(names: true)?.count ?? 0, 24, "\(state)")
        }
    }

    func testDecodesStatusAndPublicationFields() throws {
        let on = try decode(AIStatus.self, #"{"enabled":true,"state":"running","model":"qwen3:8b","counts":{"recap":{"done":1}},"failures":[]}"#)
        XCTAssertTrue(on.enabled)
        let off = try decode(AIStatus.self, #"{"enabled":false,"state":"off","counts":{},"failures":[]}"#)
        XCTAssertFalse(off.enabled)

        let book = try decode(Publication.self, """
        {"id":"b1","title":"T","activeRevisionId":"r1","tags":["Epistolary","Maritime"],"contentNotes":["Grief"]}
        """)
        XCTAssertEqual(book.tags, ["Epistolary", "Maritime"])
        XCTAssertEqual(book.contentNotes, ["Grief"])
        let plain = try decode(Publication.self, #"{"id":"b1","title":"T","activeRevisionId":"r1"}"#)
        XCTAssertNil(plain.tags)

        let item = try decode(PublicationReadingOrderItem.self, """
        {"position":13,"linear":true,"resource":{"id":"res-13"},"recap":{"text":"She trades honeydew.","model":"qwen3:8b","generatedAt":"2026-12-20T06:02:47Z"}}
        """)
        XCTAssertEqual(item.recap?.text, "She trades honeydew.")
    }

    func testModelNames() {
        XCTAssertEqual(RecapLogic.modelName("qwen3:30b-a3b-instruct-2507-q4_K_M"), "Qwen3 30B")
        XCTAssertEqual(RecapLogic.modelName("qwen3:8b"), "Qwen3 8B")
        XCTAssertEqual(RecapLogic.modelName("llama3.2:1.5b-instruct"), "Llama3.2 1.5B")
        XCTAssertEqual(RecapLogic.modelName("library/mistral:latest"), "Mistral")
        XCTAssertEqual(RecapLogic.modelName("gemma"), "Gemma")
        XCTAssertNil(RecapLogic.modelName("  "))
        XCTAssertNil(RecapLogic.modelName(nil))
        XCTAssertEqual(RecapLogic.attribution("qwen3:8b"), "Summarized by AI · Qwen3 8B")
        XCTAssertEqual(RecapLogic.attribution(nil), "Summarized by AI")
    }

    func testPreviouslyOnlyAfterABreak() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let threeDays = now.addingTimeInterval(-3 * 86_400)
        let yesterday = now.addingTimeInterval(-86_400)
        XCTAssertEqual(CatchUpLogic.away(lastRead: threeDays, now: now, jumped: false), .brief)
        XCTAssertEqual(CatchUpLogic.away(lastRead: yesterday, now: now, jumped: false), .none)
        XCTAssertEqual(CatchUpLogic.away(lastRead: threeDays, now: now, jumped: true), .none, "a chosen place is not a return")
        XCTAssertEqual(CatchUpLogic.away(lastRead: nil, now: now, jumped: false), .none, "never read: nothing to recap")
        XCTAssertEqual(CatchUpLogic.away(lastRead: now.addingTimeInterval(-8 * 86_400), now: now, jumped: false), .whole)
        XCTAssertEqual(CatchUpLogic.away(lastRead: now.addingTimeInterval(-20 * 86_400), now: now, jumped: false), .people)
    }

    func testLatestStampAcrossFormats() {
        // The app writes whole seconds; the server sends up to nanoseconds.
        let latest = RecapLogic.latest(["2026-11-19T18:28:46Z", nil, "2026-12-20T06:26:54.582239737Z", "garbage"])
        XCTAssertEqual(latest, RecapLogic.date("2026-12-20T06:26:54.582Z"))
        XCTAssertNotNil(RecapLogic.date("2026-12-20T06:26:54Z"))
        XCTAssertNil(RecapLogic.latest([nil, ""]))
    }

    private func item(_ position: Int, _ recap: String? = nil) -> PublicationReadingOrderItem {
        PublicationReadingOrderItem(position: position, resource: PublicationResource(id: "res-\(position)"),
                                    recap: recap.map { PublicationRecap(text: $0, model: "qwen3:8b") })
    }

    func testRecapsGoUnderTheirContentsRow() {
        // Spine: 0 title page, 1 part heading, 2-3 chapter one, 4 chapter two, 5 chapter three.
        let order = [item(0, "Cover."), item(1), item(2, "One."), item(3, "One, cont."), item(4, "Two."), item(5, "Three.")]
        let rows: [(id: String, resourceId: String?)] = [
            ("part", "res-1"), ("ch1", "res-2"), ("ch1-anchor", "res-2"), ("ch2", "res-4"), ("ch3", "res-5"), ("heading", nil),
        ]
        let byRow = RecapLogic.recapsByRow(rows: rows, order: order)
        XCTAssertNil(byRow["part"], "the part heading has no recap of its own")
        XCTAssertEqual(byRow["ch1"]?.map(\.text), ["One.", "One, cont."], "an unlisted section folds into the row before it")
        XCTAssertNil(byRow["ch1-anchor"], "a second row into the same section doesn't repeat it")
        XCTAssertEqual(byRow["ch2"]?.map(\.text), ["Two."])
        XCTAssertNil(byRow.values.first { $0.contains { $0.text == "Cover." } }, "sections before the contents start are left out")

        // Only what is behind the reader shows, even if the data holds more.
        let upToChapterTwo = RecapLogic.recapsByRow(rows: rows, order: order, before: 4)
        XCTAssertNil(upToChapterTwo["ch2"])
        XCTAssertNil(upToChapterTwo["ch3"])
        XCTAssertEqual(upToChapterTwo["ch1"]?.count, 2)
        XCTAssertTrue(RecapLogic.recapsByRow(rows: [], order: order).isEmpty)
    }

    func testCacheNeverSpoils() {
        XCTAssertTrue(RecapLogic.cacheUsable(cachedBoundary: 3, cachedRevision: "r1", wanted: 5, revision: "r1"))
        XCTAssertTrue(RecapLogic.cacheUsable(cachedBoundary: 5, cachedRevision: "r1", wanted: 5, revision: "r1"))
        XCTAssertFalse(RecapLogic.cacheUsable(cachedBoundary: 6, cachedRevision: "r1", wanted: 5, revision: "r1"),
                       "a list built further on would show what comes after the reader's place")
        XCTAssertFalse(RecapLogic.cacheUsable(cachedBoundary: 1, cachedRevision: "r0", wanted: 5, revision: "r1"),
                       "positions from another revision of the book mean other sections")
    }

    func testWhoFindsNamesWithoutMatchingBareTitles() {
        let items: [PublicationWho.Item] = [
            .init(name: "Wren Halloway", mentions: 2),
            .init(name: "The clerk", mentions: 2),
            .init(name: "The cold city", mentions: 2),
            .init(name: "The lower-town bells", mentions: 1),
        ]
        XCTAssertEqual(WhoLogic.find("Halloway", in: items), .found([items[0]]))
        XCTAssertEqual(WhoLogic.find("The clerk", in: items), .found([items[1]]))
        XCTAssertEqual(WhoLogic.find("The harbour master", in: items), .unknown)
        XCTAssertEqual(WhoLogic.find("The", in: items), .unknown)
        XCTAssertEqual(WhoLogic.find("Mr unknown", in: items), .unknown)
    }

    func testBookTagsMatchAndDetectOtherBooks() {
        let a = Publication(id: "a", title: "Book A", activeRevisionId: "r1", tags: ["Locked Room", "Mystery"])
        let b = Publication(id: "b", title: "Book B", activeRevisionId: "r1", tags: ["locked room", "Winter"])
        let c = Publication(id: "c", title: "Book C", activeRevisionId: "r1", tags: nil)
        let books = [a, b, c]

        XCTAssertTrue(BookTagLogic.hasOtherBooks(for: "Locked Room", excluding: "a", in: books))
        XCTAssertFalse(BookTagLogic.hasOtherBooks(for: "Mystery", excluding: "a", in: books))
        XCTAssertFalse(BookTagLogic.hasOtherBooks(for: "  ", excluding: "a", in: books))
        XCTAssertEqual(BookTagLogic.matching(tag: " LOCKED ROOM ", in: books).map(\.id), ["a", "b"])
        XCTAssertEqual(BookTagLogic.matching(tag: "", in: books), [])
    }

    func testWhoMentionedFindsKnownPeopleRespectingPlaceAndKind() {
        let wren = PublicationWho.Item(name: "Wren Halloway", description: "Courier",
                                       firstAppearance: .init(position: 0, label: "Part 1"), mentions: 5, aliases: ["Halloway"], kind: "person")
        let guild = PublicationWho.Item(name: "Watch", description: "City guard",
                                        firstAppearance: .init(position: 0, label: "Part 1"), mentions: 4, kind: "group")
        let late = PublicationWho.Item(name: "Mira Hale", description: "Archivist",
                                       firstAppearance: .init(position: 3, label: "Part 4"), mentions: 2, kind: "person")
        let items = [late, guild, wren]

        let passage = "The Watch watched while Wren slipped past Halloway's door toward Mira."
        let upToPartOne = WhoLogic.mentioned(in: passage, from: items, upto: 1, includeGroups: false)
        XCTAssertEqual(upToPartOne.map(\.name), ["Wren Halloway"], "spoilers past upto and groups stay hidden")

        let upToPartFour = WhoLogic.mentioned(in: passage, from: items, upto: 4, includeGroups: true)
        XCTAssertEqual(upToPartFour.map(\.name), ["Watch", "Wren Halloway", "Mira Hale"], "ordered by first mention")
    }
}
