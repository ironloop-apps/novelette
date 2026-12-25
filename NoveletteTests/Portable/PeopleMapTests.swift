import XCTest
@testable import Novelette

final class PeopleMapTests: XCTestCase {
    private typealias Size = MapShape.Size
    private typealias Rect = MapShape.Rect

    // MARK: Casts to try it on

    private func edge(_ a: String, _ b: String, _ kind: String, _ label: String? = nil, _ at: Int = 0) -> PublicationRelations.Edge {
        .init(a: a, b: b, kind: kind, label: label, directed: kind == "works-for" || kind == "mentor", since: .init(position: at))
    }

    private let eight: [(String, String, Int)] = [
        ("Wren Halloway", "person", 14), ("The clerk", "person", 11), ("Isolde Halloway", "person", 7), ("Corin Halloway", "person", 8),
        ("Odalys Venn", "person", 9), ("Lantern Hall", "group", 10), ("Magister Orrin Thule", "person", 9), ("Pim Aldergate", "person", 5),
    ]
    private var eightTies: [PublicationRelations.Edge] {
        [edge("The clerk", "Wren Halloway", "works-for", "hired her"), edge("Wren Halloway", "Isolde Halloway", "family", "mother and daughter"),
         edge("Wren Halloway", "Corin Halloway", "family", "brother and sister"), edge("Isolde Halloway", "Corin Halloway", "family"),
         edge("Wren Halloway", "Lantern Hall", "works-for", "eleven years at the copying desk"), edge("Odalys Venn", "Lantern Hall", "works-for", "its master"),
         edge("The clerk", "Lantern Hall", "works-for"), edge("Pim Aldergate", "Lantern Hall", "works-for", "keeps the stores"),
         edge("Magister Orrin Thule", "Wren Halloway", "enemy", "wants her maps burned")]
    }

    /// Households of four, whose heads are all something to the lead.
    private func households(_ people: Int) -> (PublicationRelations, PublicationWho) {
        let surnames = ["Marsh", "Pell", "Rook", "Sable", "Thorn", "Vale", "Orme", "Finch", "Hale", "Dray", "Locke", "Quill", "Reeves", "Ashdown", "Birch", "Crane", "Dell", "Eames", "Frost", "Gale"]
        let given = ["Agnes", "Tobias", "Lettice", "Rowan"]
        let names = ["Wren Halloway"] + (0..<(people - 1)).map { "\(given[$0 % 4]) \(surnames[$0 / 4])" }
        var edges: [PublicationRelations.Edge] = []
        for i in 1..<people {
            let place = (i - 1) % 4, head = i - place
            if place == 0 { edges.append(edge(names[0], names[i], ["ally", "rival", "works-for", "enemy"][(i / 4) % 4], i % 8 == 1 ? "a long story from years before the book" : "old friends")) }
            else { edges.append(edge(names[head], names[i], place == 1 ? "romance" : "family", "family")) }
        }
        let who = PublicationWho(upto: 9, items: names.enumerated().map { .init(name: $1, description: "Number \($0).", mentions: 100 - $0, kind: "person") })
        return (PublicationRelations(upto: 9, edges: edges), who)
    }

    private func who(_ items: [(String, String, Int)]) -> PublicationWho {
        PublicationWho(upto: 3, items: items.map { .init(name: $0.0, description: "About \($0.0)", mentions: $0.2, kind: $0.1) })
    }

    // MARK: The middle

    func testWhoStandsInTheMiddle() {
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: eightTies), who: who(eight))
        func centre(_ asked: String?, _ here: PeopleHere) -> String? { PersonMapLogic.centre(cast, asked: asked, here: here).map { cast.people[$0].name } }
        let page = PeopleHere(page: ["The clerk", "Corin Halloway"], pageCounts: ["The clerk": 1, "Corin Halloway": 3, "Lantern Hall": 9], chapter: ["Wren Halloway": 20])
        XCTAssertEqual(centre("isolde halloway", page), "Isolde Halloway", "the one asked for")
        XCTAssertEqual(centre(nil, page), "Corin Halloway", "named most on this page, and a person")
        XCTAssertEqual(centre(nil, PeopleHere(page: ["Somebody New"], pageCounts: ["Somebody New": 4], chapter: ["The clerk": 2, "Pim Aldergate": 2, "Somebody New": 5])), "The clerk", "then in this chapter")
        XCTAssertEqual(centre(nil, PeopleHere()), "Wren Halloway", "then the lead")
        XCTAssertEqual(centre("Nobody", PeopleHere()), "Wren Halloway")
        XCTAssertEqual(centre("Lantern Hall", page), "Lantern Hall", "a house, when it was asked for")
        XCTAssertNil(PersonMapLogic.centre(Cast(people: [], ties: []), asked: nil, here: page))
    }

    func testWhoStandsAround() {
        let told = PublicationRelations(upto: 1, edges: eightTies)
        let cast = CastMapLogic.cast(relations: told, who: who(eight))
        let groups = PeopleGroups.make(cast), index = PeopleGroups.index(groups, count: cast.people.count)
        let wren = PersonMapLogic.centre(cast, asked: "Wren Halloway", here: PeopleHere())!
        let here = PeopleHere(chapter: ["Isolde Halloway": 1, "Magister Orrin Thule": 1])
        let ranked = PersonMapLogic.ranked(wren, cast: cast, relations: told, here: here, groups: index)
        XCTAssertEqual(ranked.map(\.name), ["Magister Orrin Thule", "Isolde Halloway", "The clerk", "Lantern Hall", "Corin Halloway"], "this chapter's first, then the most named")
        XCTAssertEqual(ranked.map(\.here), [true, true, false, false, false])
        let all = PersonMapLogic.ring(ranked, centre: wren, count: 8)
        XCTAssertEqual(all.more, [])
        let names = all.around.map(\.name)
        XCTAssertEqual(abs(names.firstIndex(of: "Isolde Halloway")! - names.firstIndex(of: "Corin Halloway")!), 1, "a family stands side by side")
        XCTAssertEqual(PersonMapLogic.groupsAround(all, groups: index).map { groups[$0.group].name }.sorted(), ["Lantern Hall", "The Halloways"])
        XCTAssertEqual(PersonMapLogic.across(all, cast: cast).count, 2, "Isolde and Corin, the clerk and the Hall")
        let few = PersonMapLogic.ring(ranked, centre: wren, count: 3)
        XCTAssertEqual(few.around.count, 3)
        XCTAssertEqual(few.more.map(\.name), ["Lantern Hall", "Corin Halloway"])
        XCTAssertEqual(PersonMapLogic.ring(ranked, centre: wren, count: 4).more, [], "one left over needs no button")
        XCTAssertEqual(PersonMapLogic.ranked(99, cast: cast, relations: told, here: here, groups: index), [])
    }

    func testTheTrail() {
        XCTAssertEqual(PersonMapLogic.trail([], to: "Wren"), ["Wren"])
        XCTAssertEqual(PersonMapLogic.trail(["Wren", "The clerk"], to: "Pim"), ["Wren", "The clerk", "Pim"])
        XCTAssertEqual(PersonMapLogic.trail(["Wren", "The clerk", "Pim"], to: "The clerk"), ["Wren", "The clerk"], "back to somebody on it")
        XCTAssertEqual(PersonMapLogic.trail((0..<40).map(String.init), to: "x").count, 12)
    }

    // MARK: Groups

    func testGroupsHaveTheNamesAReaderWouldUse() {
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: eightTies), who: who(eight))
        let groups = PeopleGroups.make(cast)
        func members(_ name: String) -> Set<String> { Set(groups.first { $0.name == name }?.members.map { cast.people[$0].name } ?? []) }
        XCTAssertEqual(members("The Halloways"), ["Wren Halloway", "Isolde Halloway", "Corin Halloway"])
        XCTAssertEqual(members("Lantern Hall"), ["Lantern Hall", "Odalys Venn", "The clerk", "Pim Aldergate"])
        XCTAssertFalse(groups.contains { $0.members.contains { cast.people[$0].name == "Magister Orrin Thule" } }, "her enemy has none of her colours")
    }

    func testTheSameSurnameAloneIsNoFamily() {
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: [
            edge("Anna Smith", "Bo Smith", "enemy"), edge("Cy Smith", "Dora Smith", "family"), edge("Eli Smith", "Anna Smith", "ally"),
        ]), who: nil)
        let groups = PeopleGroups.make(cast)
        XCTAssertEqual(groups.map(\.name), ["The Smiths"])
        XCTAssertEqual(Set(groups[0].members.map { cast.people[$0].name }), ["Cy Smith", "Dora Smith"])
    }

    func testTwoFamiliesOfOneSurnameHaveTwoNames() {
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: [
            edge("Anna Smith", "Bo Smith", "family"), edge("Cy Smith", "Dora Smith", "family"), edge("Anna Smith", "Cy Smith", "rival"),
        ]), who: nil)
        XCTAssertEqual(Set(PeopleGroups.make(cast).map(\.name)), ["The Smiths", "The Smiths (Cy)"])
    }

    func testNobodySharesAGroupWithAnEnemy() {
        let crew = (0..<6).map { "Hand \($0)" }
        var edges = crew.map { edge($0, "The Crew", "works-for") }
        edges += [edge("Hand 1", "Hand 2", "enemy"), edge("Hand 3", "Hand 4", "rival"), edge("The Crew", "Outsider", "enemy")]
        for (n, seed) in [(25, 3), (80, 7)] {
            let (told, who) = households(n)
            var more = told
            for i in stride(from: 1, to: n - 5, by: seed) { more.edges?.append(edge(who.items![i].name, who.items![i + 1].name, i % 2 == 0 ? "enemy" : "rival", nil, 5)) }
            check(CastMapLogic.cast(relations: more, who: who))
        }
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: edges), who: who(crew.map { ($0, "person", 2) } + [("The Crew", "group", 5), ("Outsider", "person", 1)]))
        check(cast)
        let groups = PeopleGroups.make(cast)
        XCTAssertEqual(groups.map(\.name), ["The Crew"])
        XCTAssertEqual(groups[0].members.count, 5, "one of each pair at odds is left out")
    }

    private func check(_ cast: Cast) {
        let groups = PeopleGroups.make(cast), index = PeopleGroups.index(groups, count: cast.people.count)
        XCTAssertEqual(Set(groups.flatMap(\.members)).count, groups.flatMap(\.members).count, "everybody in one group at most")
        for tie in cast.ties where tie.kinds.first == .enemy || tie.kinds.first == .rival {
            XCTAssertFalse(index[tie.a] != nil && index[tie.a] == index[tie.b], "\(cast.people[tie.a].name) and \(cast.people[tie.b].name)")
        }
        XCTAssertFalse(groups.contains { $0.name.isEmpty || $0.members.count < 2 })
    }

    func testTheRestIsNamedAfterItsBusiest() {
        let names = ["Tansy", "Ebba", "Fenn", "Una"]
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: names.dropFirst().map { edge("Tansy", $0, "ally") } + [edge("Ebba", "Fenn", "ally")]), who: nil)
        XCTAssertEqual(PeopleGroups.make(cast).map(\.name), ["Around Tansy"])
    }

    func testSurnames() {
        XCTAssertEqual(PeopleGroups.surname("Old Bram Halloway"), "Halloway")
        XCTAssertEqual(PeopleGroups.surname("Mr. Sallow"), "Sallow")
        XCTAssertEqual(PeopleGroups.surname("Dr. Émile Brandt"), "Brandt")
        for alone in ["Wren", "The clerk", "Nils the ropemaker", "The Wren", ""] { XCTAssertNil(PeopleGroups.surname(alone), alone) }
        XCTAssertEqual(PeopleGroups.callName("Captain Ysolde Crake"), "Ysolde")
        XCTAssertEqual(PeopleGroups.callName("The clerk"), "the clerk")
        XCTAssertEqual(PeopleGroups.callName("wolf"), "wolf")
        XCTAssertEqual(["Halloway", "Marsh", "James", "Fox"].map(PeopleGroups.plural), ["The Halloways", "The Marshes", "The Jameses", "The Foxes"])
    }

    // MARK: Where everything goes

    private func size(_ name: String, _ scale: Double) -> Size {
        let lines = CastMapLogic.nameLines(name)
        return Size(width: Double(lines.map(\.count).max() ?? 0) * 7.4 * scale + 22, height: Double(lines.count) * 16 * scale + 14)
    }
    private func words(_ spoke: MapSpoke, _ scale: Double) -> [Size] {
        [spoke.tie.short, spoke.tie.kind.shortLabel].filter { !$0.isEmpty }.map { Size(width: Double($0.count) * 6.2 * scale + 8, height: 15 * scale + 2) }
    }

    /// Phones, an iPad beside the card and above it, and text at twice its size: nothing overlaps
    /// and nothing leaves the screen.
    func testTheRingIsClearOnEveryScreen() {
        let screens: [(Size, Bool, Double)] = [
            (Size(width: 393, height: 470), false, 1), (Size(width: 375, height: 330), false, 1), (Size(width: 440, height: 560), false, 1.15),
            (Size(width: 700, height: 660), true, 1.15), (Size(width: 1024, height: 960), true, 1.15), (Size(width: 393, height: 520), false, 2), (Size(width: 1024, height: 900), true, 2),
        ]
        for n in [2, 8, 25, 80] {
            let (told, who) = households(n)
            let small = n == 8 ? PublicationRelations(upto: 1, edges: eightTies) : told
            let cast = CastMapLogic.cast(relations: small, who: n == 8 ? self.who(eight) : who)
            let groups = PeopleGroups.make(cast), index = PeopleGroups.index(groups, count: cast.people.count)
            for (area, wide, scale) in screens {
                for centre in [0, cast.people.count / 2, cast.people.count - 1] {
                    let ranked = PersonMapLogic.ranked(centre, cast: cast, relations: small, here: PeopleHere(), groups: index)
                    let found = RingLayout.fitting(most: PersonMapLogic.limit(wide: wide)) { count in lay(ranked, centre, count, cast, groups, area, scale) }
                    guard let (count, made) = found else { return XCTFail("\(n) people on \(area) at \(scale)") }
                    let what = "\(n) people, \(count) around \(centre) on \(area) at \(scale)"
                    if scale < 1.5, area.height > 400 { XCTAssertGreaterThanOrEqual(made.0.around.count, min(ranked.count, wide ? 11 : 7), what) }
                    clear(made.1, area, what)
                    XCTAssertEqual(made.1.words.filter { $0 == nil }.count, 0, "\(what): every line has its words")
                    XCTAssertEqual(made.1.more == nil, made.0.more.isEmpty, what)
                }
            }
        }
    }

    private func lay(_ ranked: [MapSpoke], _ centre: Int, _ count: Int, _ cast: Cast, _ groups: [PeopleGroup], _ area: Size, _ scale: Double) -> ((PersonMap, RingLayout.Placement), cost: Int)? {
        let map = PersonMapLogic.ring(ranked, centre: centre, count: count)
        let made = RingLayout.place(centre: size(cast.people[centre].name, scale * 1.1), nodes: map.around.map { size($0.name, scale) },
                                    more: map.more.isEmpty ? nil : size("+\(map.more.count) more", scale), words: map.around.map { words($0, scale) },
                                    groups: PersonMapLogic.groupsAround(map, groups: PeopleGroups.index(groups, count: cast.people.count)).map { ($0.places, Size(width: Double(groups[$0.group].name.count) * 6 * scale, height: 14 * scale)) }, in: area)
        return made.map { ((map, $0.placement), $0.cost) }
    }

    private func clear(_ p: RingLayout.Placement, _ area: Size, _ what: String) {
        let names = p.nodes + [p.centre] + (p.more.map { [$0] } ?? []), words = p.words.compactMap { $0?.rect }, groups = p.groups.compactMap { $0 }
        let all = names + words + groups
        for (i, r) in all.enumerated() {
            XCTAssertTrue(r.minX >= 0 && r.minY >= 0 && r.maxX <= area.width && r.maxY <= area.height, "\(what): \(r) is on the screen")
            for other in all.dropFirst(i + 1) { XCTAssertFalse(r.intersects(other), "\(what): \(r) and \(other)") }
        }
        for (node, word) in zip(p.nodes, p.words) {
            guard let word else { continue }
            let line = RingLayout.visible(p.centre, node)
            XCTAssertTrue(CastMapLayout.crosses(line.from, line.to, word.rect), "\(what): the words are on their line")
        }
    }

    func testTheRingWithNobodyOrNoRoom() {
        let alone = RingLayout.place(centre: Size(width: 100, height: 40), nodes: [], words: [], in: Size(width: 300, height: 300))
        XCTAssertEqual(alone?.placement.centre.midX, 150)
        XCTAssertNil(RingLayout.place(centre: Size(width: 100, height: 40), nodes: [Size](repeating: Size(width: 120, height: 60), count: 12), words: [], in: Size(width: 200, height: 200)))
        XCTAssertNil(RingLayout.place(centre: Size(width: 10, height: 10), nodes: [Size(width: 50, height: 50)], words: [], in: Size(width: 0, height: 0)))
        let one = RingLayout.place(centre: Size(width: 60, height: 30), nodes: [Size(width: 60, height: 30)], words: [[]], in: Size(width: 300, height: 300))
        XCTAssertEqual(one?.placement.words, [nil], "a line that has nothing to say")
        XCTAssertEqual(one?.cost, 0)
        XCTAssertNil(RingLayout.fitting(most: 8) { _ in nil as (Int, cost: Int)? })
    }

    // MARK: Everyone

    func testEverybodyIsInTheListOnce() {
        for n in [8, 25, 80] {
            let (told, who) = households(n)
            let cast = CastMapLogic.cast(relations: told, who: who), groups = PeopleGroups.make(cast)
            let here = PeopleHere(chapter: ["Agnes Marsh": 2, "Wren Halloway": 1])
            let sections = EveryoneLogic.sections(cast, groups: groups, here: here)
            XCTAssertEqual(sections.first?.title, "In This Chapter")
            XCTAssertEqual(sections.first?.people.count, 2)
            XCTAssertEqual(sections.flatMap(\.people).sorted(), Array(cast.people.indices), "\(n) people")
            XCTAssertEqual(Set(sections.map(\.title)).count, sections.count)
            let bubbles = EveryoneLogic.bubbles(cast, groups: groups, here: here)
            XCTAssertEqual(bubbles.flatMap(\.people).sorted(), Array(cast.people.indices))
            XCTAssertTrue(bubbles.dropLast().contains { $0.title == "The Marshes" })
            XCTAssertLessThanOrEqual(bubbles.count, max(6, n / 3), "far fewer bubbles than people")
        }
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: [edge("A", "B", "enemy")]), who: nil)
        XCTAssertEqual(EveryoneLogic.sections(cast, groups: [], here: PeopleHere()).map(\.title), ["Everyone Else"])
    }

    func testSearching() {
        var told = who(eight)
        told.items?[1].aliases = ["Mr. Hob"]
        let cast = CastMapLogic.cast(relations: PublicationRelations(upto: 1, edges: eightTies), who: told)
        func search(_ q: String) -> [String] { EveryoneLogic.search(q, cast, who: told).map { cast.people[$0].name } }
        XCTAssertEqual(search("hob"), ["The clerk"], "by another name")
        XCTAssertEqual(search(" WREN").first, "Wren Halloway")
        XCTAssertEqual(Set(search("hallow")), ["Wren Halloway", "Isolde Halloway", "Corin Halloway"])
        XCTAssertEqual(search("zz"), [])
        XCTAssertEqual(search("").count, 8)
    }

    func testOneGroupByItself() {
        let (told, who) = households(80)
        let cast = CastMapLogic.cast(relations: told, who: who), groups = PeopleGroups.make(cast)
        let family = EveryoneLogic.only(groups[0].members, of: cast)
        XCTAssertEqual(family.people.count, 4)
        XCTAssertEqual(family.ties.count, 3)
        XCTAssertTrue(family.ties.allSatisfy { $0.a < $0.b })
    }

    func testGroupNamesOnTheMapOfEveryone() {
        let (told, who) = households(25)
        let cast = CastMapLogic.cast(relations: told, who: who), groups = PeopleGroups.make(cast)
        let sizes = cast.people.map { size($0.name, 1) }
        let p = CastMapLayout.place(cast, sizes: sizes, aspect: 1, groups: groups.map(\.members))
        XCTAssertEqual(p.circles, groups.map(\.members))
        let labels = EveryoneLogic.labels(groups.map { ($0.members, Size(width: Double($0.name.count) * 6, height: 13)) }, names: p.names)
        XCTAssertGreaterThanOrEqual(labels.compactMap { $0 }.count, groups.count - 1)
        for label in labels.compactMap({ $0 }) { XCTAssertFalse(p.names.contains { $0.intersects(label) }) }
    }
}
