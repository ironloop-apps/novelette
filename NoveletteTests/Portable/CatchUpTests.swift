import XCTest
@testable import Novelette

final class CatchUpTests: XCTestCase {
    private let all: Set<AIFeature> = [.previously, .lost, .series]

    func testWhatIsReadyComesFirst() {
        XCTAssertEqual(CatchUpLogic.parts(on: all, hasRecap: true, series: .ready, begun: true), [.chapters, .scene, .earlier])
        XCTAssertEqual(CatchUpLogic.parts(on: all, hasRecap: true, series: .none, begun: true), [.chapters, .scene])
        XCTAssertEqual(CatchUpLogic.parts(on: all, hasRecap: false, series: .ready, begun: true), [.earlier, .scene, .chapters],
                       "in book two's first chapter the book before comes first, and why there is no recap last")
        XCTAssertEqual(CatchUpLogic.parts(on: all, hasRecap: false, series: .pending, begun: false), [.earlier], "not opened yet")
        XCTAssertEqual(CatchUpLogic.parts(on: all, hasRecap: false, series: .none, begun: false), [])
        XCTAssertEqual(CatchUpLogic.parts(on: [.lost], hasRecap: true, series: .ready, begun: true), [.scene], "only what is switched on")
        XCTAssertEqual(CatchUpLogic.parts(on: [], hasRecap: true, series: .ready, begun: true), [])
    }

    func testWhatIsStillOpenComesBeforeWhatIsBeingWritten() {
        let all = CatchUpLogic.features
        func parts(recap: Bool = true, series: SeriesState = .none, begun: Bool = true, questions: Bool = true, on: Set<AIFeature>? = nil) -> [CatchUpLogic.Part] {
            CatchUpLogic.parts(on: on ?? all, hasRecap: recap, series: series, begun: begun, questions: questions)
        }
        XCTAssertEqual(parts(), [.chapters, .open, .scene])
        XCTAssertEqual(parts(series: .ready), [.chapters, .open, .scene, .earlier])
        XCTAssertEqual(parts(recap: false, series: .ready), [.earlier, .open, .scene, .chapters])
        XCTAssertEqual(parts(questions: false), [.chapters, .scene], "nothing raised, nothing said")
        XCTAssertEqual(parts(series: .ready, begun: false), [.earlier])
        XCTAssertEqual(parts(on: [.previously, .lost]), [.chapters, .scene], "switched off")
    }

    func testNeverRead() {
        XCTAssertTrue(CatchUpLogic.neverRead(lastRead: nil, progress: nil, finished: false))
        XCTAssertTrue(CatchUpLogic.neverRead(lastRead: nil, progress: 0, finished: false))
        XCTAssertFalse(CatchUpLogic.neverRead(lastRead: nil, progress: 0.42, finished: false), "a place without a date is still a place")
        XCTAssertFalse(CatchUpLogic.neverRead(lastRead: nil, progress: nil, finished: true))
        XCTAssertFalse(CatchUpLogic.neverRead(lastRead: Date(), progress: nil, finished: false))
    }

    func testSentences() {
        func sentences(_ text: String) -> [String] { SectionText(text: text).sentences() }
        XCTAssertEqual(sentences("“Stop!” he said. Mr. Pike went to St. Ives… Then 2.5 miles more?!"), ["“Stop!” he said.", "Mr. Pike went to St. Ives…", "Then 2.5 miles more?!"])
        XCTAssertEqual(sentences("One line\nAnother"), ["One line", "Another"])
        XCTAssertEqual(sentences(""), [])
        XCTAssertEqual(sentences("No end"), ["No end"])
    }

    func testTheEndOfARecap() {
        let text = "Wren showed the clerk a map. It smoked. He asked her to chart the cold city. She said yes. Wren packed. Corin came along."
        XCTAssertEqual(CatchUpLogic.ending(text), "Wren packed. Corin came along.")
        XCTAssertEqual(CatchUpLogic.ending("Wren showed the clerk a map. He asked her to chart the cold city. She said yes."),
                       "Wren showed the clerk a map. He asked her to chart the cold city. She said yes.", "nobody is \"he\" before he is named")
        XCTAssertEqual(CatchUpLogic.ending("Ann rode. Bo swam. He c. He d. He e. He f."), "He c. He d. He e. He f.", "but not the whole of it")
        XCTAssertEqual(CatchUpLogic.ending("Only one."), "Only one.")
        XCTAssertEqual(CatchUpLogic.ending(""), "")
    }

    func testWhoMattersNow() {
        func item(_ name: String, _ n: Int, _ kind: String? = "person") -> PublicationWho.Item { .init(name: name, mentions: n, kind: kind) }
        let who = PublicationWho(upto: 9, items: [item("Wren Halloway", 40), item("Thule", 30), item("The clerk", 5), item("Corin Halloway", 4), item("Lantern Hall", 50, "group"),
                                                  item("Pim", 3), item("Ebba", 2)])
        func names(_ recap: String) -> [String] { CatchUpLogic.whoMatters(who, recap: recap).map(\.name) }
        XCTAssertEqual(names("The clerk paid Pim at Lantern Hall. Corin kept watch while Ebba slept."), ["The clerk", "Corin Halloway", "Pim", "Ebba"])
        XCTAssertEqual(names("Pim left."), ["Pim", "Wren Halloway", "Thule"], "and who the book is about")
        XCTAssertEqual(names(""), ["Wren Halloway", "Thule", "The clerk"])
        XCTAssertEqual(CatchUpLogic.whoMatters(nil, recap: "Pim left."), [])
    }

    func testEveryChapterLeadsToItsPage() {
        func section(_ n: Int, _ label: String?, _ recap: String) -> PublicationPreviously.Section { .init(position: n, label: label, recap: recap) }
        var order = (0..<5).map { PublicationReadingOrderItem(position: $0, resource: PublicationResource(id: "r\($0)")) }
        order[3].line = "Edda gives the coat away."
        let sections = [section(2, "Two", "A."), section(3, "Three", "B."), section(4, "Three", "C.")]
        let raw = PublicationPreviously(before: 5, available: true, source: "recaps", text: "A. B. C.", sections: sections)
        XCTAssertNil(CatchUpLogic.together(raw))
        XCTAssertEqual(CatchUpLogic.chapters(raw), [.init(position: 2, title: "Two", text: "A."), .init(position: 3, title: "Three", text: "B.\n\nC.")], "a chapter in two files is one")
        let stitched = PublicationPreviously(before: 5, available: true, source: "previously_on", text: "All of it.", sections: sections)
        XCTAssertEqual(CatchUpLogic.together(stitched), "All of it.")
        XCTAssertEqual(CatchUpLogic.chapters(stitched, order: order), [.init(position: 2, title: "Two", text: nil), .init(position: 3, title: "Three", text: "Edda gives the coat away.")])
        let bare = PublicationPreviously(before: 1, available: true, source: "recaps", text: "x", sections: [section(0, nil, "x")])
        XCTAssertEqual(CatchUpLogic.chapters(bare) { _ in "Dawn" }.map(\.title), ["Dawn"])
    }

    func testTheContentsLine() throws {
        let json = """
        {"position": 4, "resource": {"id": "r4"}, "recap": {"text": "Long."}, "line": "Edda gives the coat to Constable Harrow."}
        """
        let item = try JSONDecoder().decode(PublicationReadingOrderItem.self, from: Data(json.utf8))
        let rows = RecapLogic.recapsByRow(rows: [(id: "n", resourceId: "r4")], order: [item])
        XCTAssertEqual(rows["n"]?.first?.line, "Edda gives the coat to Constable Harrow.")
        XCTAssertTrue(RecapLogic.recapsByRow(rows: [(id: "n", resourceId: "r4")], order: [item], before: 4).isEmpty, "not of the chapter being read")
    }
}
