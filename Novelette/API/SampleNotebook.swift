import Foundation

/// The tours' How This World Works, Still Open and good places to stop (`-notebook`; without it the
/// sample server is an older one that has none of them). `-worldState writing` or `none`. The stops are
/// of the cast's text (`-castDemo`), where a scene's last words stand only once. All of it is invented.
enum SampleNotebook {
    private static let arguments = ProcessInfo.processInfo.arguments
    static let enabled = arguments.contains("-notebook")
    private static let state = arguments.firstIndex(of: "-worldState").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } ?? "ready"

    static let kinds: Set<String> = ["world", "questions", "stops"]
    static var switches: [String: Bool] { enabled ? ["world": true, "openQuestions": true, "stops": true] : [:] }

    static func answer(_ kind: String, book: String) -> (Int, J) {
        guard enabled else { return (404, [:]) }
        switch kind {
        case "world": return (200, world(book))
        case "questions": return (200, questions(book))
        default: return (200, stops(book))
        }
    }

    private static func spot(_ quote: Int, _ at: Double) -> J {
        ["position": 0, "resourceId": "res-0", "section": "Part 1", "progression": at, "quote": String(Sample.prose[quote].prefix(48))]
    }

    private static func world(_ book: String) -> J {
        guard book == "b-1", state != "none" else { return ["status": "none", "entries": [J]()] }
        guard state != "writing" else { return ["status": "writing", "entries": [J]()] }
        func entry(_ id: String, _ topic: String, _ name: String, _ text: String, _ quote: Int, earlier: [(String, Int)] = [], first: String? = nil) -> J {
            var entry: J = ["id": id, "topic": topic, "name": name, "text": text, "told": spot(quote, Double(quote) * 0.03)]
            // `first`: what it was called to begin with.
            if !earlier.isEmpty {
                entry["earlier"] = earlier.enumerated().map { i, version -> J in
                    ["topic": topic, "name": i == 0 ? first ?? name : name, "text": version.0, "told": spot(version.1, Double(version.1) * 0.03)]
                }
            }
            return entry
        }
        return ["status": "ready", "model": SampleAI.model, "entries": [
            entry("w1", "magic", "Warm maps", "A map drawn of a street that will burn stays warm until it has. Folding it doesn't put it out.", 5,
                  earlier: [("Some maps are warm when they are unrolled.", 0), ("A warm map smokes where the ink is newest.", 1)], first: "Odd maps"),
            entry("w2", "magic", "Drawing ahead", "Wren draws in her sleep, and what she draws hasn't happened yet.", 2),
            entry("w3", "rule", "The mapmaker's rule", "A map may be sold once. Copied, it shows only the streets as they were.", 7),
            entry("w4", "place", "The cold city", "On no chart that survived. It is said never to have burned.", 6,
                  earlier: [("A city the clerk speaks of and nobody has seen.", 5)]),
            entry("w5", "place", "The counting-house", "Where maps are bought. Its candle has never agreed to stay lit.", 1),
            entry("w6", "place", "The lower town", "Below the harbour. Its bells are never right, and everyone goes by them.", 3),
            entry("w7", "group", "The lamplighters", "They come out at dusk, whatever the bells say, and are the only clock anybody trusts.", 9),
            entry("w8", "term", "Northern quarter", "The part of a map that is drawn last, and burns first.", 0),
            entry("w9", "customs", "Lying politely", "At a sale both sides lie a little. Not to is taken as an insult.", 4),
        ] as [J]]
    }

    private static func questions(_ book: String) -> J {
        // The finished one: the book ends without answering one of them.
        if book == "b-2" {
            let left: J = ["id": "q8", "text": "Who planted the first tree?", "raised": spot(4, 0.12), "leftOpen": true]
            let told: J = ["id": "q7", "text": "Will the letter be sent?", "raised": spot(1, 0.03), "answer": "It is, in the last week of the harvest.",
                           "answeredAt": spot(7, 0.21)]
            return ["status": "ready", "model": SampleAI.model, "open": [left] as [J], "answered": [told] as [J]]
        }
        guard book == "b-1" else { return ["status": "ready", "open": [J](), "answered": [J]()] }
        func open(_ id: String, _ text: String, _ quote: Int) -> J { ["id": id, "text": text, "raised": spot(quote, Double(quote) * 0.03)] }
        return ["status": "ready", "model": SampleAI.model, "open": [
            open("q5", "Who wants a map of the cold city?", 6),
            open("q4", "Why has the cold city never burned?", 6),
            open("q3", "What is the clerk not saying?", 4),
            open("q2", "Why do the bells disagree?", 3),
        ] as [J], "answered": [
            ["id": "q1", "text": "Who drew the map on the table?", "raised": spot(0, 0), "answer": "Wren did, the night before, in her sleep.", "answeredAt": spot(2, 0.06)] as J,
        ] as [J]]
    }

    private static func stops(_ book: String) -> J {
        guard book == "b-1", SampleCast.enabled else { return ["publicationId": book, "stops": [J]()] }
        return ["publicationId": book, "stops": SampleCast.sceneEnds.enumerated().map { i, words -> J in
            ["position": 1, "resourceId": "res-1", "anchor": words, "start": i * 1000, "end": i * 1000 + words.count]
        }]
    }
}
