import XCTest
@testable import Novelette

final class PersonCardTests: XCTestCase {
    // MARK: Names in the text

    private func named(_ text: String, _ people: [NamedPerson]) -> [String] {
        NameIndex(people).hits(in: SectionText(text: text)).map { people[$0.person].name }
    }

    private let halloways = [
        NamedPerson(name: "Wren Halloway"), NamedPerson(name: "Corin Halloway"), NamedPerson(name: "The clerk"),
        NamedPerson(name: "Captain Ysolde Crake", aliases: ["the captain"]), NamedPerson(name: "Lantern Hall", kind: "group"),
        NamedPerson(name: "Old Bram Halloway"), NamedPerson(name: "Nils the ropemaker"),
    ]

    func testWholeWordsAndOtherNames() {
        XCTAssertEqual(named("Wren’s map lay by the clerk. “Wrenching,” said Captain Crake.", halloways), ["Wren Halloway", "The clerk", "Captain Ysolde Crake"])
        XCTAssertEqual(named("Ysolde laughed, and so did Bram Halloway and Nils.", halloways), ["Captain Ysolde Crake", "Old Bram Halloway", "Nils the ropemaker"])
        XCTAssertEqual(named("The captain sailed. A clerk wrote. CRAKE!", halloways), ["Captain Ysolde Crake", "Captain Ysolde Crake"], "a clerk is not the clerk")
        XCTAssertEqual(named("wren feathers", halloways), [], "the bird")
        XCTAssertEqual(named("At Lantern Hall a hall lantern hung.", halloways), ["Lantern Hall"])
    }

    func testTheSameSurnameIsNobodyAlone() {
        XCTAssertEqual(named("Halloway came in. Corin Halloway followed.", halloways), ["Corin Halloway"])
        XCTAssertEqual(named("Anna Crake is somebody else; so is Wren Tolland.", halloways), [])
        let pair = [NamedPerson(name: "Lady Perpetua Ashdown"), NamedPerson(name: "Lucian Ashdown"), NamedPerson(name: "Marguerite Ashdown")]
        XCTAssertEqual(named("Lady Ashdown met Lucian; the Ashdown name was old.", pair), ["Lady Perpetua Ashdown", "Lucian Ashdown"])
        let captains = [NamedPerson(name: "Edwin Holt", aliases: ["the captain"]), NamedPerson(name: "Mara Finch", aliases: ["the captain"])]
        XCTAssertEqual(named("The captain spoke to Finch.", captains), ["Mara Finch"])
    }

    func testNamesThatAreWords() {
        let people = [NamedPerson(name: "Will"), NamedPerson(name: "Rose Tanner"), NamedPerson(name: "May"), NamedPerson(name: "Hope Lark")]
        XCTAssertEqual(named("Will you come? I will. Then Will laughed. “Will said so.”", people), ["Will", "Will"])
        XCTAssertEqual(named("Rose bushes grew. She saw Rose there. Rose's hat was red.", people), ["Rose Tanner", "Rose Tanner"])
        XCTAssertEqual(named("In May it rained. It was May 4. “Ask May about it.” Hope is a thing. We hope. He met Hope Lark.", people), ["May", "Hope Lark"])
        XCTAssertEqual(named("They asked Will, and Will’s brother.", people), ["Will", "Will"])
    }

    func testAccentsTitlesAndInitials() {
        let people = [NamedPerson(name: "Dr. Émile Brandt"), NamedPerson(name: "J. R. Hale"), NamedPerson(name: "Jean-Luc Moreau")]
        XCTAssertEqual(named("Emile saw Doctor Brandt. Dr. Brandt nodded. Hale and Jean-Luc left.", people),
                       ["Dr. Émile Brandt", "Dr. Émile Brandt", "Dr. Émile Brandt", "J. R. Hale", "Jean-Luc Moreau"])
        XCTAssertEqual(named("", people), [])
        XCTAssertEqual(NameIndex([]).hits(in: SectionText(text: "Nobody here.")), [])
        XCTAssertEqual(named("Tom met Tom.", [NamedPerson(name: "Tom"), NamedPerson(name: "tom")]), ["Tom", "Tom"], "the same name twice in the list")
    }

    func testEightyPeople() {
        let first = ["Ada", "Bram", "Cleo", "Dov", "Esme", "Finn", "Gita", "Hugo", "Ines", "Jory"], last = ["Marsh", "Pell", "Quill", "Rook", "Sable", "Thorn", "Vale", "Wick"]
        let people = last.flatMap { l in first.map { NamedPerson(name: "\($0) \(l)") } }
        XCTAssertEqual(people.count, 80)
        let text = people.map { "Then \($0.name) spoke." }.joined(separator: " ")
        XCTAssertEqual(named(text, people), people.map(\.name))
        XCTAssertEqual(named("Ada spoke to Thorn.", people), [], "eight Adas and ten Thorns")
        let long = SectionText(text: String(repeating: text + "\n", count: 60))
        let index = NameIndex(people)
        let start = Date()
        XCTAssertEqual(index.hits(in: long).count, 80 * 60)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "a long section, even unoptimised")
    }

    // MARK: Places in the text

    private func book(_ sections: [String]) -> BookText {
        BookText(items: sections.enumerated().map { i, html in
            PublicationReadingOrderItem(position: i, resource: PublicationResource(id: "res-\(i)", href: "ch\(i).xhtml", contentHtml: html, textLength: html.count))
        }, revision: "r1")
    }

    private let cast = [NamedPerson(name: "Wren Halloway"), NamedPerson(name: "The clerk")]

    private func spot(_ position: Int, _ end: String, page start: String? = nil, chapter: Int? = nil) -> ReadingSpot {
        ReadingSpot(position: position, end: PagePoint(fraction: 0.5, quote: end),
                    page: start.map { .init(position: position, start: PagePoint(fraction: 0.5, quote: $0), end: PagePoint(fraction: 0.5, quote: end)) }, chapter: chapter ?? position)
    }

    func testLastSeenSkipsThePageAndStopsAtThePlace() async {
        let text = book([
            "<h1>Part 1</h1><p>Wren drew a map. It smoked.</p><p>“You drew this,” said the clerk.</p>",
            "<h1>Part 2</h1><p>The clerk waited. Rain fell on the wall.</p><p>Here Wren stopped to look.</p><p>And Wren never told the clerk why.</p>",
            "<p>Wren dies.</p>",
        ])
        let here = spot(1, "Here Wren stopped to look.", page: "Rain fell")
        let wren = await text.last(0, of: cast, here)
        XCTAssertEqual(wren?.position, 0, "not the one on the page, nor the ones after it")
        XCTAssertEqual(wren?.excerpt.text, "Wren drew a map.")
        XCTAssertEqual(wren?.inChapter, false)
        let clerk = await text.last(1, of: cast, here)
        XCTAssertEqual(clerk?.position, 1)
        XCTAssertEqual(clerk?.excerpt, Excerpt(before: "", name: "The clerk", after: " waited."))
        XCTAssertEqual(clerk?.inChapter, true)
        let people = await text.here(cast, here)
        XCTAssertEqual(people, PeopleHere(page: ["Wren Halloway"], pageCounts: ["Wren Halloway": 1], chapter: ["Wren Halloway": 1, "The clerk": 1]))
        let all = await text.all(0, of: cast, here)
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.shown.map(\.position), [1, 0], "the latest first")
        let start = await text.last(0, of: cast, spot(0, "Wren drew a map.", page: "Part 1"))
        XCTAssertNil(start, "only ever on this page")
        let done = await text.last(0, of: cast, ReadingSpot(position: .max, end: PagePoint(fraction: 1), chapter: 2))
        XCTAssertEqual(done?.position, 2, "a finished book is open to its end")
    }

    func testSomebodyNewIsFoundAtOnce() async {
        let text = book(["<p>Wren waited.</p>", "<p>Rain.</p><p>A woman called Maren Oakes sold her bread.</p><p>“Maren,” said Wren, “come.”</p><p>Maren ran off with it all.</p>"])
        let name = PersonCardLogic.nameIn("said Maren")
        XCTAssertEqual(name, "Maren")
        let people = cast + [NamedPerson(name: "Maren")]
        let here = spot(1, "“Maren,” said Wren, “come.”", page: "“Maren,” said Wren")
        let first = await text.first(2, of: people, here)
        XCTAssertEqual(first?.excerpt.text, "A woman called Maren Oakes sold her bread.")
        XCTAssertEqual(first.map { PersonCardLogic.firstTitle($0) { "Part \($0 + 1)" } }, "First named earlier in this chapter")
        XCTAssertEqual(first?.locator(revision: "r1").highlight, "Maren")
        let onPage = await text.first(2, of: people, spot(1, "A woman called Maren Oakes sold her bread.", page: "Rain."))
        XCTAssertEqual(onPage.map { PersonCardLogic.firstTitle($0) { _ in nil } }, "First named on this page")
        let nobody = await text.first(2, of: people, spot(1, "Rain.", page: "Rain."))
        XCTAssertNil(nobody, "nothing of what comes next")
    }

    func testAChapterThatStartsInTheMiddleOfItsFile() async {
        let text = book(["<p>Wren slept. Wren woke.</p><p id=\"two\">The clerk came to Wren.</p><p>More.</p>"])
        var here = spot(0, "More.", page: "More.")
        here.chapterFragment = "two"
        let found = await text.here(cast, here)
        XCTAssertEqual(found.chapter, ["Wren Halloway": 1, "The clerk": 1])
        here.chapterFragment = nil
        let whole = await text.here(cast, here)
        XCTAssertEqual(whole.chapter["Wren Halloway"], 3)
    }

    func testWhereATieWasTold() async {
        let text = book(["<p>Wren slept.</p><p>The clerk woke.</p><p>So the clerk hired Wren at last.</p>"])
        let all = ReadingSpot(position: 0, end: PagePoint(fraction: 1), chapter: 0)
        let told = await text.together(0, 1, of: cast, in: 0, all)
        XCTAssertEqual(told?.excerpt.text, "So the clerk hired Wren at last.")
        let early = await text.together(0, 1, of: cast, in: 0, spot(0, "The clerk woke."))
        XCTAssertNil(early)
    }

    func testSpotsWithoutWords() {
        let text = SectionText(text: "One two three four five six seven eight nine ten")
        XCTAssertEqual(text.string(0..<text.end(of: PagePoint(fraction: 0.5))), "One two three four five ", "never into a word that wasn't reached")
        XCTAssertEqual(text.end(of: PagePoint(fraction: 1)), text.bytes.count)
        XCTAssertEqual(text.end(of: PagePoint(fraction: 0)), 0)
        XCTAssertEqual(text.start(of: PagePoint(fraction: 0.1, quote: "  three\n four ")), 8)
        XCTAssertEqual(text.end(of: PagePoint(fraction: 0.3, quote: "not there")), text.end(of: PagePoint(fraction: 0.3)))
        let twice = SectionText(text: "He said. " + String(repeating: "Words go on. ", count: 40) + "He said. End.")
        XCTAssertGreaterThan(twice.start(of: PagePoint(fraction: 0.95, quote: "He said.")), 400, "the copy nearest the page")
        XCTAssertEqual(SectionText(text: "").fraction(at: 0), 0)
    }

    func testSavedPlacesGoNoFurtherThanFindDoes() {
        let items = (0..<3).map { PublicationReadingOrderItem(position: $0, resource: PublicationResource(id: "res-\($0)", textLength: 24_000)) }
        let place = PublicationLocator(revisionId: "r", resourceId: "res-1", progression: 0.3)
        let spot = FindLogic.spot(book: nil, locator: place, in: items, revisionId: "r")
        XCTAssertEqual(spot?.position, 1)
        XCTAssertEqual(spot?.end.fraction ?? 0, 0.35, accuracy: 0.001)
        XCTAssertNil(FindLogic.spot(book: nil, locator: nil, in: items, revisionId: "r"))
    }

    func testSentences() {
        func excerpt(_ text: String, _ name: String, upTo end: String? = nil) -> String {
            func at(_ words: String) -> Range<Int> {
                let r = text.range(of: words)!
                return text[..<r.lowerBound].utf8.count..<text[..<r.upperBound].utf8.count
            }
            return SectionText(text: text).excerpt(at(name), upTo: end.map { at($0).upperBound } ?? text.utf8.count).text
        }
        XCTAssertEqual(excerpt("It rained. “Go,” said Mr. Pike to J. Hale. Nobody went.", "Pike"), "“Go,” said Mr. Pike to J. Hale.")
        XCTAssertEqual(excerpt("“Who?” “Pike is here!” he said.", "Pike"), "“Pike is here!” he said.", "with who says it")
        XCTAssertEqual(excerpt("He sat. “Eels?!” asked Pike. Nobody did.", "Pike"), "“Eels?!” asked Pike.", "and what")
        XCTAssertEqual(excerpt("“Eels?” Pike waited.", "Pike"), "Pike waited.")
        XCTAssertEqual(excerpt("Title\nPike rowed 2.5 miles… and slept.", "Pike"), "Pike rowed 2.5 miles…")
        XCTAssertEqual(excerpt("Pike opened the door and there stood his father.", "Pike", upTo: "door"), "Pike opened the door…", "nothing past the place")
        let long = "When " + String(repeating: "the long rain fell and fell ", count: 12) + "Pike rowed " + String(repeating: "on and on ", count: 30) + "home."
        let cut = excerpt(long, "Pike")
        XCTAssertTrue(cut.hasPrefix("…") && cut.hasSuffix("…") && cut.contains(" Pike rowed "))
        XCTAssertLessThan(cut.count, 215)
    }

    // MARK: The card

    private let relations = PublicationRelations(upto: 5, edges: [
        .init(a: "The clerk", b: "Wren Halloway", kind: "works-for", label: "hired her", directed: true, since: .init(position: 0, label: "Part 1")),
        .init(a: "The clerk", b: "Pim", kind: "rival", label: "Rival", since: .init(position: 1)),
        .init(a: "The clerk", b: "Pim", kind: "ally", label: "share a desk now", since: .init(position: 4)),
        .init(a: "Isolde", b: "Wren Halloway", kind: "family", label: "mother and daughter", since: .init(position: 0)),
        .init(a: "Isolde", b: "Wren Halloway", kind: "enemy", since: .init(position: 3)),
        .init(a: "The clerk", b: "The clerk", kind: "ally"),
    ])

    func testTiesAsTheyStandNow() {
        let ties = TieLogic.ties(of: "the clerk", in: relations)
        XCTAssertEqual(ties.map(\.other), ["Wren Halloway", "Pim"])
        XCTAssertEqual(ties[0].lead, "To Wren Halloway")
        XCTAssertEqual(PeopleGroups.inSentence("The clerk"), "the clerk")
        XCTAssertEqual(PeopleGroups.inSentence("Theodora"), "Theodora")
        XCTAssertEqual(ties[0].words, "Works for · hired her")
        XCTAssertEqual(ties[0].short, "hired her")
        XCTAssertEqual(ties[1].kind, .ally, "a rival who became an ally is one")
        XCTAssertEqual(TieLogic.ties(of: "The clerk", in: relations, upto: 2)[1].kind, .rival, "but not before it is told")
        XCTAssertEqual(TieLogic.ties(of: "The clerk", in: relations, upto: 2)[1].words, "Rival")
        let wren = TieLogic.ties(of: "Wren Halloway", in: relations)
        XCTAssertEqual(wren[0].lead, "The clerk to them")
        XCTAssertEqual(wren[1].lead, "With Isolde")
        XCTAssertEqual(wren[1].kind, .family, "family stays family")
        XCTAssertEqual(wren[1].words, "Family · mother and daughter · now enemy")
        XCTAssertEqual(TieLogic.ties(of: "Nobody", in: relations), [])
        XCTAssertEqual(TieLogic.ties(of: "Wren", in: nil), [])
    }

    func testLabelsForALine() {
        XCTAssertEqual(TieLogic.short("chart the cold city together", .ally), "ally")
        XCTAssertEqual(TieLogic.short(" childhood friend ", .ally), "childhood friend")
        XCTAssertEqual(TieLogic.short(nil, .other), "")
        XCTAssertEqual(TieLogic.short("buys her maps", .other), "buys her maps")
    }

    func testTheCard() {
        var clerk = PublicationWho.Item(name: "The clerk", description: "Brings commissions.", firstAppearance: .init(position: 0, label: "Part 1"), aliases: ["Hob", "the clerk"])
        let near = PersonCardLogic.card(clerk, relations: relations, here: PeopleHere(page: ["The clerk", "Pim"], chapter: ["Wren Halloway": 9]))
        XCTAssertEqual(near.ties.map(\.other), ["Pim"], "who is on the page comes first")
        XCTAssertEqual(near.also, "Also called Hob")
        XCTAssertEqual(near.who, "Brings commissions.")
        XCTAssertEqual(PersonCardLogic.card(clerk, relations: relations, here: PeopleHere(page: [], chapter: ["Pim": 2])).ties.map(\.other), ["Pim"])
        XCTAssertEqual(PersonCardLogic.card(clerk, relations: relations).ties.map(\.other), ["Wren Halloway"])
        clerk.latest = .init(text: "hides the bell rope", position: 4)
        clerk.status = .init(state: "missing", position: 4)
        let now = PersonCardLogic.card(clerk, relations: nil, upto: 4) { "Part \($0 + 1)" }
        XCTAssertEqual(now.who, "Brings commissions.")
        XCTAssertEqual(now.lately, "Last: hides the bell rope")
        XCTAssertEqual(now.status, "Missing, as of Part 5")
        let before = PersonCardLogic.card(clerk, relations: nil, upto: 3)
        XCTAssertNil(before.lately)
        XCTAssertNil(before.status, "nothing ahead of the reader")
        clerk.status = .init(state: "alive")
        XCTAssertNil(PersonCardLogic.card(clerk, relations: nil).status, "only what the app has words for")
        clerk.status = .init(state: "away")
        XCTAssertEqual(PersonCardLogic.card(clerk, relations: nil).status, "Away, as far as you've read")
        XCTAssertEqual(PersonCardLogic.question(now), "What do I know about the clerk so far?")
        XCTAssertEqual(PersonCardLogic.question(PersonCardLogic.new("Maren")), "Who is Maren?")
    }

    func testNamesInASelection() {
        XCTAssertEqual(PersonCardLogic.nameIn("said Maren Oakes, and"), "Maren Oakes")
        XCTAssertEqual(PersonCardLogic.nameIn("Maren’s"), "Maren")
        XCTAssertEqual(PersonCardLogic.nameIn("The harbour master"), "The harbour master")
        XCTAssertEqual(PersonCardLogic.nameIn("Then Captain Crake"), "Captain Crake")
        XCTAssertNil(PersonCardLogic.nameIn("over the wall and far away"))
        XCTAssertNil(PersonCardLogic.nameIn("walked"))
        XCTAssertNil(PersonCardLogic.nameIn(" … "))
    }

    /// As the server documents them, in a shape nobody knows, or missing.
    func testTheNewFieldsAreOptional() throws {
        let json = """
        {"upto": 7, "items": [
          {"name": "Wren Halloway", "kind": "person", "mentions": 9, "description": "keeper of the bell tower",
           "firstAppearance": {"position": 1, "label": "Part 1"}, "aliases": ["Wren", "The Night Ringer"],
           "names": ["Wren Halloway", "The Night Ringer", "Miss Halloway", "Halloway", "Wren"],
           "latest": {"text": "hides the bell rope from the magister", "position": 7, "label": "Part 2"},
           "status": {"state": "missing", "position": 6, "place": {"position": 6, "sectionLabel": "Part 2", "quote": "Nobody had seen Wren since the flood.", "locator": {}}}},
          {"name": "B", "status": "dead", "latest": 7, "aliases": null, "names": "B"},
          {"name": "C"}]}
        """
        let who = try JSONDecoder().decode(PublicationWho.self, from: Data(json.utf8))
        XCTAssertEqual(who.items?.count, 3)
        let wren = try XCTUnwrap(who.items?.first)
        XCTAssertEqual(wren.names?.count, 5)
        XCTAssertEqual(wren.status?.place?.quote, "Nobody had seen Wren since the flood.")
        XCTAssertNil(wren.status?.place?.locator, "an empty one opens nothing")
        XCTAssertEqual(PersonCardLogic.card(wren, relations: nil).status, "Missing, as of Part 2")
        XCTAssertNil(who.items?[1].status)
        XCTAssertNil(who.items?[1].latest)
        XCTAssertEqual(try JSONDecoder().decode(PublicationWho.self, from: JSONEncoder().encode(who)), who, "kept for offline as it came")

        let told = """
        {"upto": 7, "nodes": [{"name": "The Guard", "kind": "group"}], "edges": [
          {"a": "Magister Thule", "b": "Wren", "kind": "ally", "label": "hides her from the guard", "directed": false, "since": {"position": 7, "label": "Part 2"},
           "place": {"position": 7, "sectionLabel": "Part 2", "quote": "Thule drew the curtain.",
                     "locator": {"revisionId": "r", "resourceId": "res_9", "href": "p2.xhtml", "position": 7, "progression": 0.41, "highlight": "Thule drew the curtain."}},
           "history": [{"kind": "enemy", "label": "had her dismissed", "position": 2, "place": {}}, {"kind": "ally", "label": "hides her from the guard", "position": 7, "place": {}}]},
          {"a": "Ada", "b": "Wren", "kind": "family", "label": "sisters", "since": {"position": 1, "label": "Part 1"}, "place": {},
           "now": {"kind": "enemy", "label": "testifies against her", "position": 7, "place": {}},
           "history": [{"kind": "ally", "label": "share a room", "position": 1}, {"kind": "enemy", "label": "testifies against her", "position": 7}]},
          {"a": "Wren", "b": "The Guard", "kind": "works-for", "directed": true, "member": true},
          {"a": "Wren", "b": "Pim", "kind": "rival", "history": "none", "place": 4}]}
        """
        let relations = try JSONDecoder().decode(PublicationRelations.self, from: Data(told.utf8))
        let ties = TieLogic.ties(of: "Wren", in: relations)
        XCTAssertEqual(ties.map(\.other), ["Magister Thule", "Ada", "The Guard", "Pim"])
        XCTAssertEqual(ties[0].before.map(\.kind), ["enemy"])
        XCTAssertEqual(PersonCardLogic.sinceLine(ties[0]) { _ in nil }, "since Part 2 · before: had her dismissed")
        XCTAssertEqual(ties[0].place?.locator?.progression, 0.41)
        XCTAssertEqual(ties[1].words, "Family · sisters · now enemy: testifies against her")
        XCTAssertEqual(PersonCardLogic.sinceLine(ties[1]) { _ in nil }, "since Part 1 · before: share a room")
        XCTAssertNil(ties[1].place)
        XCTAssertEqual(ties[2].words, "Member")
        XCTAssertEqual(ties[2].short, "member")
        XCTAssertEqual(TieLogic.ties(of: "The Guard", in: relations)[0].lead, "Wren to them")
        XCTAssertTrue(CastMapLogic.cast(relations: relations, who: nil).people.first { $0.name == "The Guard" }?.isGroup == true)
        XCTAssertEqual(CastMapLogic.cast(relations: relations, who: nil).ties.count, 4)
        XCTAssertEqual(ties[3].words, "Rival")
        XCTAssertNil(PersonCardLogic.sinceLine(ties[3]) { _ in nil })
    }

    /// The server's own list of how a name is written: nothing is guessed beside it.
    func testNamesAsTheServerKnowsThem() {
        let people = [NamedPerson(name: "Grace Holloway", forms: ["Grace Holloway", "Miss Holloway", "Grace"]), NamedPerson(name: "Thomas Holloway", forms: ["Thomas Holloway", "Thomas"])]
        XCTAssertEqual(named("Then Grace saw Miss Holloway’s hat. Holloway left with grace. Thomas Holloway stayed.", people),
                       ["Grace Holloway", "Grace Holloway", "Thomas Holloway"])
    }
}
