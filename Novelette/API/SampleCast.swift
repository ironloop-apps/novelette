import Foundation

/// `-castDemo`: a big cast for the first sample book, for the Cast Map. All names are made up.
enum SampleCast {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-castDemo")

    /// The book was started over: there is nobody to show until it is read again.
    nonisolated(unsafe) private static var startedOver = false
    private static let lock = NSLock()
    static func startOver() { lock.lock(); startedOver = true; lock.unlock() }
    private static var nobody: Bool { lock.lock(); defer { lock.unlock() }; return startedOver }

    /// name, kind, description, sections that name them.
    private static let people: [(String, String, String, Int)] = [
        ("Wren Halloway", "person", "A mapmaker at Lantern Hall whose maps show places shortly before they burn.", 14),
        ("The clerk", "person", "Brings Wren her commissions and asks her to chart the cold city.", 11),
        ("Isolde Halloway", "person", "Wren's mother, who gave up maps after the harbour fire.", 7),
        ("Corin Halloway", "person", "Wren's younger brother, apprenticed to the lamplighters.", 8),
        ("Old Bram Halloway", "person", "Their grandfather, who drew the first map of the northern quarter.", 4),
        ("Odalys Venn", "person", "Master of Lantern Hall.", 9),
        ("Teodor Venn", "person", "Her son, who would rather sail.", 6),
        ("Lantern Hall", "group", "The counting-house where Wren has inked maps for eleven years.", 10),
        ("Pim Aldergate", "person", "Keeps the ink stores and everybody's secrets.", 5),
        ("Sister Maren", "person", "Looks after the lower-town bells.", 4),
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

    private static let ties: [(String, String, String, String)] = [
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
        ("Sister Maren", "The harbour master", "ally", "rings for his ships"),
        ("Wren Halloway", "The cold city", "other", "charted from smoke"),
    ]

    private static let part1: [String: Any] = ["position": 0, "label": "Part 1"]

    static func who(book: String, upto: Int) -> [String: Any] {
        let items = upto < 0 || nobody ? [] : people.map { name, kind, description, mentions -> J in
            ["name": name, "kind": kind, "description": description, "firstAppearance": part1, "mentions": mentions]
        }
        return ["publicationId": book, "upto": upto, "requestedUpto": upto, "items": items, "model": "claude"]
    }

    static func relations(book: String) -> [String: Any] {
        if nobody { return ["publicationId": book, "upto": -1, "requestedUpto": -1, "nodes": [J](), "edges": [J]()] }
        let nodes = people.map { name, _, description, _ -> J in ["name": name, "description": description, "firstAppearance": part1] }
        let edges = ties.map { a, b, kind, label -> J in
            ["a": a, "b": b, "kind": kind, "label": label, "directed": kind == "works-for" || kind == "mentor", "since": part1]
        }
        return ["publicationId": book, "upto": 0, "requestedUpto": 0, "nodes": nodes, "edges": edges]
    }
}
