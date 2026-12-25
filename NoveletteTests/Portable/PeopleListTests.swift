import XCTest
@testable import Novelette

final class PeopleListTests: XCTestCase {
    private func item(_ name: String, _ kind: String? = "person", _ mentions: Int = 1, aliases: [String]? = nil) -> PublicationWho.Item {
        .init(name: name, description: "About \(name).", firstAppearance: .init(position: 3, label: "Part 4"), mentions: mentions, aliases: aliases, kind: kind)
    }

    private func names(_ sections: [PeopleListLogic.Section]) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: sections.map { ($0.part.rawValue, $0.people.map(\.name)) })
    }

    func testThisPageThenThisChapterThenTheRest() {
        let items = [item("Wren", "person", 9), item("The clerk", "person", 7), item("Lantern Hall", "group", 6), item("Corin", nil, 5), item("The cold city", "place", 8), item("Pim", "person", 2)]
        let here = PeopleHere(page: ["Corin", "The cold city"], pageCounts: ["Corin": 1], chapter: ["Corin": 1, "Pim": 4, "The clerk": 2, "The cold city": 3])
        let sections = PeopleListLogic.sections(items, here: here)
        XCTAssertEqual(sections.map(\.part), [.page, .chapter, .others])
        XCTAssertEqual(names(sections), ["page": ["Corin"], "chapter": ["Pim", "The clerk"], "others": ["Wren", "Lantern Hall"]], "places are behind their switch")
        XCTAssertEqual(PeopleListLogic.sections(items, here: PeopleHere()).map(\.part), [.others], "without the text, one list")
        XCTAssertEqual(PeopleListLogic.sections([], here: here), [])
    }

    func testEverybodyOnceInACastOfEighty() {
        let items = (0..<80).map { item("Person \($0)", $0 % 9 == 0 ? "place" : "person", 80 - $0) }
        let here = PeopleHere(page: ["Person 5", "Person 70"], chapter: Dictionary(uniqueKeysWithValues: (1..<30).map { ("Person \($0)", $0) }))
        let all = PeopleListLogic.sections(items, here: here).flatMap(\.people).map(\.name)
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertEqual(all.count, items.filter(PeopleListLogic.isPerson).count)
        XCTAssertEqual(all.prefix(3), ["Person 5", "Person 70", "Person 29"])
    }

    func testBookTwoKnowsThePeopleOfBookOne() {
        var maren = item("Maren Holt", "person", 9, aliases: ["the keeper"])
        maren.latest = .init(text: "sails at last", position: 40, label: "Part 41")
        maren.status = .init(state: "missing", position: 41, place: BookPlace(position: 41))
        let first = [maren, item("Tobias Crane"), item("Gull Rock", "place")].map { EarlierPerson($0, book: "Book 1, Notes") }
        XCTAssertNil(first[0].item.firstAppearance, "its places are another book's")
        XCTAssertEqual(first[0].item.latest?.text, "sails at last")
        XCTAssertEqual(PersonCardLogic.card(first[0].item, relations: nil, upto: 0).status, "Missing, as far as you've read")
        XCTAssertEqual(PersonCardLogic.card(first[0].item, relations: nil, upto: 0).lately, "Last: sails at last")

        // Nothing finished in book two yet: they are all there is, the ones on the page first.
        let start = PeopleListLogic.sections([], earlier: first, here: PeopleHere(page: ["Tobias Crane"], chapter: ["Tobias Crane": 1]))
        XCTAssertEqual(names(start), ["page": ["Tobias Crane"], "earlier": ["Maren Holt"]])
        // Later the new book tells of them itself, under whichever name.
        XCTAssertEqual(PeopleListLogic.returning(first, beside: [item("The Keeper")]).map(\.item.name), ["Tobias Crane", "Gull Rock"])
        XCTAssertEqual(PeopleListLogic.returning(first, beside: [item("Holt", "person", 1, aliases: ["Maren Holt"]), item("Tobias Crane")]).map(\.item.name), ["Gull Rock"])
        XCTAssertEqual(PeopleListLogic.returning(first + first, beside: []).count, 3, "in two volumes, listed once")
    }

    func testSearchByAnyName() {
        var hob = item("The clerk", "person", 1, aliases: ["Mr. Hob"])
        hob.names = ["The clerk", "Hobart"]
        let items = [item("Hobbs"), hob, item("Wren")]
        XCTAssertEqual(PeopleListLogic.search("hob", in: items).map(\.name), ["Hobbs", "The clerk"])
        XCTAssertEqual(PeopleListLogic.search("hobart", in: items).map(\.name), ["The clerk"])
        XCTAssertEqual(PeopleListLogic.search("about wren", in: items).map(\.name), ["Wren"])
    }
}
