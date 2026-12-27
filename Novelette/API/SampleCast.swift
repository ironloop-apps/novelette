import Foundation

/// `-castDemo`: a big cast for the first sample book, for the person card and the Cast Map, and a
/// text that names them. `-cast 8`, `-cast 25`, `-cast 80` and `-cast 200` are casts of that size. All names
/// are made up.
enum SampleCast {
    private static let size: Int? = {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-cast"), i + 1 < args.count { return Int(args[i + 1]) }
        return args.contains("-castDemo") ? base.count : nil
    }()
    static var enabled: Bool { size != nil }

    /// Books started over: they have no place, and nobody to show until they are read again.
    nonisolated(unsafe) private static var startedOver: Set<String> = []
    private static let lock = NSLock()
    static func startOver(_ book: String) { lock.lock(); startedOver.insert(book); lock.unlock() }
    private static var nobody: Bool { lock.lock(); defer { lock.unlock() }; return startedOver.contains("b-1") }
    /// The book as the library has it, without its place once it was started over.
    static func placed(_ book: [String: Any]) -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        guard let id = book["id"] as? String, startedOver.contains(id) else { return book }
        return book.filter { $0.key != "totalProgression" && $0.key != "lastReadAt" }
    }

    /// name, kind, description, sections that name them.
    private static let base: [(String, String, String, Int)] = [
        ("Wren Halloway", "person", "A mapmaker at Lantern Hall whose maps show places shortly before they burn.", 14),
        ("The clerk", "person", "Brings Wren her commissions and asks her to chart the cold city.", 11),
        ("Isolde Halloway", "person", "Wren's mother, who gave up maps after the harbour fire.", 7),
        ("Corin Halloway", "person", "Wren's younger brother, apprenticed to the lamplighters.", 8),
        ("Old Bram Halloway", "person", "Their grandfather, who drew the first map of the northern quarter.", 4),
        ("Odalys Venn", "person", "Master of Lantern Hall.", 9),
        ("Teodor Venn", "person", "Her son, who would rather sail.", 6),
        ("Lantern Hall", "group", "The counting-house where Wren has inked maps for eleven years.", 10),
        ("Pim Aldergate", "person", "Keeps the ink stores and everybody's secrets.", 5),
        ("Sister Beate", "person", "Looks after the lower-town bells.", 4),
        ("The harbour master", "person", "Owes Wren a favour he would rather forget.", 8),
        ("Captain Ysolde Crake", "person", "Runs the night ferry and does not ask questions.", 7),
        ("Jory Crake", "person", "Her first mate and nephew.", 4),
        ("The Night Ferry Crew", "group", "Six sailors and a dog.", 5),
        ("Lamplighters' Guild", "group", "Keeps a list of names nobody is allowed to read aloud.", 8),
        ("Magister Orrin Thule", "person", "Head of the lamplighters.", 9),
        ("Hesper Quill", "person", "The guild's archivist, tired of its list.", 6),
        ("Tamsin Reed", "person", "An apprentice lamplighter and Corin's friend.", 5),
        ("Davit Moss", "person", "Lights the bridge lamps.", 2),
        ("Inspector Halvard Stroud", "person", "Investigates the fires, and Wren.", 9),
        ("Constable Ines Farrow", "person", "Believes Wren before Stroud does.", 5),
        ("The Fire Office", "group", "Pays for warnings and blames whoever brings them.", 4),
        ("Lady Perpetua Ashdown", "person", "Buys maps of places that no longer exist.", 7),
        ("Lucian Ashdown", "person", "Her husband, who sells the land under them.", 5),
        ("Marguerite Ashdown", "person", "Their daughter, engaged to Teodor against her will.", 4),
        ("Mr. Sallow", "person", "Lady Ashdown's agent.", 6),
        ("Ashdown Land and Reclamation Company", "group", "Owns more of the burned quarter each year.", 5),
        ("Nils the ropemaker", "person", "Saw who was on the quay.", 2),
        ("Widow Tansy", "person", "Rents Wren her attic room.", 3),
        ("Ebba", "person", "Widow Tansy's granddaughter.", 2),
        ("Professor Anselm Wick", "person", "Taught Wren to survey.", 4),
        ("Rosalind Wick", "person", "His sister, who mapped the cold city once.", 5),
        ("The Survey College", "group", "Struck Rosalind's name from its rolls.", 3),
        ("Dean Hargrave", "person", "Signed the order.", 3),
        ("Fenn", "person", "A boy who sells yesterday's newspapers.", 2),
        ("Balthazar Pike", "person", "Prints the maps the college won't.", 3),
        ("Una Pike", "person", "Sets his type.", 2),
        ("The cold city", "place", "A city that has never burned and that no surviving map records.", 9),
    ]

    private static let baseTies: [(String, String, String, String)] = [
        ("Wren Halloway", "The clerk", "ally", "chart the cold city together"),
        ("Wren Halloway", "Isolde Halloway", "family", "daughter and mother"),
        ("Wren Halloway", "Corin Halloway", "family", "brother and sister"),
        ("Isolde Halloway", "Corin Halloway", "family", "mother and son"),
        ("Old Bram Halloway", "Isolde Halloway", "family", "father and daughter"),
        ("Old Bram Halloway", "Wren Halloway", "mentor", "taught her to draw"),
        ("Wren Halloway", "Lantern Hall", "works-for", "eleven years"),
        ("Wren Halloway", "Odalys Venn", "works-for", "her best mapmaker"),
        ("Odalys Venn", "Lantern Hall", "works-for", "its master"),
        ("Odalys Venn", "Teodor Venn", "family", "mother and son"),
        ("The clerk", "Lantern Hall", "works-for", "counting-house clerk"),
        ("Pim Aldergate", "Lantern Hall", "works-for", "keeps the stores"),
        ("Pim Aldergate", "The clerk", "ally", "share a desk"),
        ("Wren Halloway", "The harbour master", "ally", "he owes her a favour"),
        ("The harbour master", "Captain Ysolde Crake", "rival", "the berth by the steps"),
        ("Captain Ysolde Crake", "Jory Crake", "family", "aunt and nephew"),
        ("Captain Ysolde Crake", "The Night Ferry Crew", "works-for", "their captain"),
        ("Jory Crake", "The Night Ferry Crew", "works-for", "first mate"),
        ("Jory Crake", "Teodor Venn", "ally", "teaches him to sail"),
        ("Captain Ysolde Crake", "Wren Halloway", "ally", "takes her across"),
        ("Magister Orrin Thule", "Lamplighters' Guild", "works-for", "its head"),
        ("Hesper Quill", "Lamplighters' Guild", "works-for", "its archivist"),
        ("Corin Halloway", "Lamplighters' Guild", "works-for", "apprentice"),
        ("Tamsin Reed", "Lamplighters' Guild", "works-for", "apprentice"),
        ("Davit Moss", "Lamplighters' Guild", "works-for", "the bridge lamps"),
        ("Corin Halloway", "Tamsin Reed", "romance", "neither has said so"),
        ("Magister Orrin Thule", "Corin Halloway", "mentor", "his apprentice"),
        ("Magister Orrin Thule", "Wren Halloway", "enemy", "wants her maps burned"),
        ("Hesper Quill", "Magister Orrin Thule", "rival", "over the list"),
        ("Hesper Quill", "The clerk", "romance", "letters, unsigned"),
        ("Inspector Halvard Stroud", "The Fire Office", "works-for", "inspector"),
        ("Constable Ines Farrow", "The Fire Office", "works-for", "constable"),
        ("Constable Ines Farrow", "Inspector Halvard Stroud", "works-for", "his constable"),
        ("Inspector Halvard Stroud", "Wren Halloway", "enemy", "suspects her of the fires"),
        ("Constable Ines Farrow", "Wren Halloway", "ally", "warns her"),
        ("Lady Perpetua Ashdown", "Lucian Ashdown", "romance", "married"),
        ("Lady Perpetua Ashdown", "Marguerite Ashdown", "family", "mother and daughter"),
        ("Lucian Ashdown", "Marguerite Ashdown", "family", "father and daughter"),
        ("Marguerite Ashdown", "Teodor Venn", "romance", "engaged"),
        ("Mr. Sallow", "Lady Perpetua Ashdown", "works-for", "her agent"),
        ("Mr. Sallow", "The harbour master", "enemy", "holds his debts"),
        ("Lucian Ashdown", "Ashdown Land and Reclamation Company", "works-for", "owner"),
        ("Mr. Sallow", "Ashdown Land and Reclamation Company", "works-for", "agent"),
        ("Lady Perpetua Ashdown", "Odalys Venn", "rival", "old quarrel"),
        ("Lady Perpetua Ashdown", "Wren Halloway", "other", "buys her maps"),
        ("Lucian Ashdown", "Magister Orrin Thule", "ally", "a private arrangement"),
        ("Nils the ropemaker", "Mr. Sallow", "enemy", "saw him on the quay"),
        ("Widow Tansy", "Ebba", "family", "grandmother"),
        ("Widow Tansy", "Wren Halloway", "ally", "her landlady"),
        ("Professor Anselm Wick", "Rosalind Wick", "family", "brother and sister"),
        ("Professor Anselm Wick", "Wren Halloway", "mentor", "taught her to survey"),
        ("Professor Anselm Wick", "The Survey College", "works-for", "professor"),
        ("Dean Hargrave", "The Survey College", "works-for", "dean"),
        ("Dean Hargrave", "Rosalind Wick", "enemy", "had her struck off"),
        ("Rosalind Wick", "The clerk", "ally", "told him of the city"),
        ("Balthazar Pike", "Una Pike", "family", "father and daughter"),
        ("Balthazar Pike", "Rosalind Wick", "ally", "prints her maps"),
        ("Sister Beate", "The harbour master", "ally", "rings for his ships"),
        ("Wren Halloway", "The cold city", "other", "charted from smoke"),
    ]

    /// The main people of the small cast, two of whom come late in the list above.
    private static let few = ["Wren Halloway", "The clerk", "Isolde Halloway", "Corin Halloway", "Odalys Venn", "Lantern Hall", "The harbour master", "Magister Orrin Thule"]

    /// Eleven more households, for the cast of eighty. Each knows somebody of the cast above.
    private static let houses: [(String, [String], String)] = [
        ("Marsh", ["Agnes", "Tobias", "Lettice", "Rowan"], "Sister Beate"), ("Pell", ["Osric", "Hanne", "Ivo", "Clemence"], "The harbour master"),
        ("Rook", ["Severin", "Dorothea", "Kit", "Alba"], "Mr. Sallow"), ("Sable", ["Minna", "Gregor", "Elke", "Jonas"], "Lady Perpetua Ashdown"),
        ("Thorn", ["Ambrose", "Philippa", "Wilf", "Nerys"], "Magister Orrin Thule"), ("Vale", ["Cassia", "Edmund", "Tilda", "Bertil"], "Captain Ysolde Crake"),
        ("Orme", ["Ulric", "Sunniva", "Piers", "Maud"], "Professor Anselm Wick"), ("Finch", ["Barnaby", "Odette", "Silas", "Wilhelmina"], "Balthazar Pike"),
        ("Hale", ["Thea", "Marius", "Joan", "Linus"], "Odalys Venn"), ("Dray", ["Ebenezer", "Cosima", "Roland", "Petra"], "The Fire Office"),
        ("Locke", ["Ottilie", "Casper", "Vera", "Magnus"], "Dean Hargrave"),
    ]

    /// Thirty more behind those, for a cast of two hundred: each knows a house that was there before.
    private static let far: [(String, [String], String)] = {
        let surnames = ["Abbot", "Bexley", "Cobb", "Dunmore", "Elling", "Farthing", "Garrick", "Hollis", "Ivory", "Jessop", "Kettle", "Larkin", "Mundy", "Norcross", "Oakden",
                        "Pruitt", "Quarles", "Rudge", "Selby", "Tolland", "Usher", "Varley", "Wexcombe", "Yarrow", "Zeller", "Amory", "Blythe", "Cardew", "Denham", "Everard"]
        let given = ["Alma", "Bruno", "Carys", "Dorian", "Effie", "Florian", "Greta", "Hugo"]
        return surnames.enumerated().map { i, surname in
            let friend = houses[i % houses.count]
            return (surname, (0..<4).map { given[(i + $0 * 3) % given.count] }, "\(friend.1[i % 4]) \(friend.0)")
        }
    }()
    private static let allHouses = (size ?? 0) > 82 ? houses + far : houses

    private static let people: [(String, String, String, Int)] = {
        guard let size else { return [] }
        if size <= few.count { return base.filter { few.contains($0.0) } }
        let more = allHouses.flatMap { house, names, friend in
            names.enumerated().map { i, name in ("\(name) \(house)", "person", i == 0 ? "Head of the \(house) household, and known to \(friend)." : "Of the \(house) household.", 3 - min(i, 2)) }
        }
        return Array((base + more).prefix(size))
    }()

    private static let ties: [(String, String, String, String)] = {
        let names = Set(people.map(\.0))
        let more = allHouses.enumerated().flatMap { n, house -> [(String, String, String, String)] in
            let own = house.1.map { "\($0) \(house.0)" }
            let next = allHouses[(n + 1) % allHouses.count]
            return [(own[0], house.2, ["ally", "works-for", "rival"][n % 3], ["old friends", "does their books", "never forgave them"][n % 3]),
                    (own[0], own[1], "romance", "married"), (own[0], own[2], "family", "parent and child"), (own[1], own[2], "family", "parent and child"),
                    (own[2], own[3], "family", "siblings"), (own[3], "\(next.1[3]) \(next.0)", n % 2 == 0 ? "ally" : "enemy", n % 2 == 0 ? "school friends" : "a duel")]
        }
        return (baseTies + more).filter { names.contains($0.0) && names.contains($0.1) }
    }()

    // MARK: The text

    /// Somebody met in the part being read, whom the finished parts don't have.
    static let newcomer = "Maren Oakes"

    /// A part of the book that names its people: all of them in the first, a scene of a few in the second.
    static func paragraphs(part: Int) -> [String] {
        switch part {
        case 0:
            let told = people.enumerated().map { i, person -> String in
                let name = inText(person.0)
                switch i % 3 {
                case 0: return "The ledger had a line for \(name), as it had for everybody."
                case 1: return "Wren had once drawn a street for \(name), and it had burned on a Tuesday."
                default: return "Nobody asked \(name) about the smoke, and \(name) did not offer."
                }
            }
            return Sample.prose + told + ["“You will chart it for me,” said the clerk, and Wren Halloway, who had never refused a map, held out her hand for the money."]
        case 1:
            let met = ["Corin Halloway came down to the harbour wall with soot on both sleeves.",
                       "A woman called \(newcomer) wheeled a barrow of eels along the harbour wall, and nobody could have said where she came from."]
            let scene = ["“You came back,” said the clerk, and looked past Wren at the water.", "Maren set the barrow down beside them without being asked to.",
                         "Corin was late again. The lamps on the bridge stood dark, and Wren counted them twice.", "“Eels?” asked Maren. Nobody wanted eels.",
                         "The harbour master counted his ships and pretended not to know them.", "“He'll come,” Wren said. “Corin always does, once there's nothing left to carry.”"]
            var text: [String] = met
            for round in 0..<10 {
                text.append(asides[round].line)
                text += scene
                for i in [round * 3 + 3, round * 3 + 4] { text.append(Sample.prose[i % Sample.prose.count]) }
            }
            return text
        default:
            return Sample.prose + ["Corin Halloway drowned that winter, and Wren burned every map she had."] + Sample.prose
        }
    }

    /// One line in each round of the scene that a margin note belongs to (`-marginNotes`).
    private static let asides: [(line: String, anchor: String, kind: String, note: String)] = [
        ("In the chandler's window an athanor stood cold.", "athanor", "word", "A furnace that keeps an even heat for days; alchemists used it."),
        ("Somebody had chalked a pilcrow on the bollard.", "pilcrow", "word", "The paragraph sign, ¶."),
        ("“You'll want a coin for the ferryman,” said the clerk.", "a coin for the ferryman", "allusion", "In Greek myth the dead pay Charon to be rowed across. He is joking, mostly."),
        ("The dog watch was half over.", "dog watch", "knowledge", "Two short watches between four and eight in the evening, so that a crew's hours change from day to day."),
        ("It still smelled of the fire on Tuesday.", "the fire on Tuesday", "earlier", "The street Wren had drawn is the one that burned."),
        ("A binnacle lamp swung, and nobody steered.", "binnacle", "word", "The case beside the wheel that holds a ship's compass."),
        ("The tide was making, by the sound of it.", "tide was making", "phrase", "Coming in."),
        ("Someone whistled, which is bad luck on a quay.", "bad luck on a quay", "knowledge", "Whistling was said to call up a wind."),
        ("They had an hour before slack water.", "slack water", "word", "The short while between tides when nothing moves."),
        ("The lamps went out like the seven foolish virgins'.", "seven foolish virgins", "allusion", "A slip of the clerk's: in the parable there are five."),
    ]

    /// The last words of three of its scenes, for the good places to stop.
    static let sceneEnds: [String] = [3, 5, 8].map { asides[$0].line }

    static let hasNotes = ProcessInfo.processInfo.arguments.contains("-marginNotes")
    static func marginNotes(position: Int?) -> [String: Any] {
        guard hasNotes, enabled, position ?? 1 == 1 else { return ["notes": [J]()] }
        return ["notes": asides.map { aside -> J in
            var note: J = ["position": 1, "resourceId": "res-1", "anchor": aside.anchor, "kind": aside.kind, "text": aside.note, "model": "claude"]
            if aside.kind == "earlier" { note["earlier"] = ["position": 0, "resourceId": "res-0", "section": "Part 1", "quote": "it had burned on a Tuesday"] as J }
            return note
        }]
    }

    private static func inText(_ name: String) -> String { name.hasPrefix("The ") ? "the" + name.dropFirst(3) : name }

    private static let part1: [String: Any] = ["position": 0, "label": "Part 1"]

    static func who(book: String, upto: Int) -> [String: Any] {
        let items = upto < 0 || nobody ? [] : people.map { name, kind, description, mentions -> J in
            var item: J = ["name": name, "kind": kind, "description": description, "firstAppearance": part1, "mentions": mentions]
            if name == "The clerk" { item["aliases"] = ["Mr. Hob"] }
            if name == "Wren Halloway" { item["latest"] = ["text": "takes the money for a map of the cold city", "position": 0, "label": "Part 1"] as J }
            if name == "Old Bram Halloway" { item["status"] = ["state": "dead", "position": 0, "place": ["position": 0, "sectionLabel": "Part 1"] as J] as J }
            return item
        }
        return ["publicationId": book, "upto": upto, "requestedUpto": upto, "items": items, "model": "claude"]
    }

    static func relations(book: String) -> [String: Any] {
        if nobody { return ["publicationId": book, "upto": -1, "requestedUpto": -1, "nodes": [J](), "edges": [J]()] }
        let nodes = people.map { name, _, description, _ -> J in ["name": name, "description": description, "firstAppearance": part1] }
        let edges = ties.map { a, b, kind, label -> J in
            var edge: J = ["a": a, "b": b, "kind": kind, "label": label, "directed": kind == "works-for" || kind == "mentor", "since": part1]
            if kind == "works-for", people.contains(where: { $0.0 == b && $0.1 == "group" }) { edge["member"] = true }
            if a == "Magister Orrin Thule", b == "Wren Halloway" {
                edge["history"] = [["kind": "mentor", "label": "once her teacher", "position": 0] as J, ["kind": kind, "label": label, "position": 0] as J]
            }
            return edge
        }
        return ["publicationId": book, "upto": 0, "requestedUpto": 0, "nodes": nodes, "edges": edges]
    }
}
