import Foundation

// Which of the server's AI book tools the reader has on. The server keeps the choices, so every
// device agrees; this device keeps a copy, and holds a change made offline until it can be sent.

/// One tool with its own switch. The raw value is the server's name for it.
enum AIFeature: String, CaseIterable, Codable, Hashable {
    case previously, lost, openQuestions, series, who, connections, timeline, world, ask, talk, theories, explain, marginNotes, stops, words, wordPractice
    case afterword, clues, year
    case libraryAsk, before, nextRead, mood, recommendations, tags

    enum Group: String, CaseIterable, Identifiable {
        case reading = "While Reading", finished = "After a Book", choosing = "Your Library"
        var id: String { rawValue }
        var features: [AIFeature] { AIFeature.allCases.filter { $0.group == self && !$0.isPart } }
    }

    var group: Group {
        switch self {
        case .previously, .lost, .openQuestions, .series, .who, .connections, .timeline, .world, .ask, .talk, .theories, .explain, .marginNotes, .stops, .words, .wordPractice: return .reading
        case .afterword, .clues, .year: return .finished
        case .libraryAsk, .before, .nextRead, .mood, .recommendations, .tags: return .choosing
        }
    }

    var title: String {
        switch self {
        case .previously: return "Catch Up: Last Chapters"
        case .who: return "People"
        case .connections: return "Cast Map"
        case .timeline: return "Timeline"
        case .world: return "How This World Works"
        case .lost: return "Catch Up: This Scene"
        case .openQuestions: return "Catch Up: Still Open"
        case .ask, .talk: return "Ask"
        case .theories: return "My Theories"
        case .explain: return "Explain"
        case .marginNotes: return "Margin Notes"
        case .stops: return "Good Places to Stop"
        case .words: return "Word Explanations"
        case .wordPractice: return "Word Practice"
        case .afterword: return "After the Last Page"
        case .series: return "Catch Up: Earlier Books"
        case .clues: return "The Clues You Missed"
        case .year: return "Year in Books Summary"
        case .libraryAsk: return "Answers in Search"
        case .before: return "What Kind of Read"
        case .nextRead, .mood: return "What to Read Next"
        case .recommendations: return "Recommendations"
        case .tags: return "Tags and Content Notes"
        }
    }

    /// One plain line under the switch.
    var line: String {
        switch self {
        case .previously: return "Recaps of the chapters you've finished, and a line for each."
        case .who: return "Everyone you've met, and Who Is This? on a selected name."
        case .connections: return "What the people are to each other, on a map and on their cards."
        case .timeline: return "What happened when, in books that jump in time."
        case .world: return "The magic, science, rules and places a book has explained so far."
        case .lost: return "Where you are, who is there, and what led here."
        case .openQuestions: return "What the book has asked and not answered yet, and what it has."
        case .ask, .talk: return "Answers about a book, only from what you've read."
        case .theories: return "Your guesses, checked once you finish the book."
        case .explain: return "Explains a passage you select."
        case .marginNotes: return "A small mark beside a word or a hint, with a short note behind it."
        case .stops: return "How far it is to a scene's end that comes before the chapter's."
        case .words: return "What a saved word means in its sentence."
        case .wordPractice: return "Your saved words again, just before you'd forget them."
        case .afterword: return "The ending explained, once you've finished."
        case .series: return "What happened in the books before this one."
        case .clues: return "What a mystery had told you all along, once you've finished."
        case .year: return "A few written lines about your reading year."
        case .libraryAsk: return "Answers from everything you've read, in all your books."
        case .before: return "How long, how hard and what to expect, on an unopened book's page."
        case .nextRead, .mood: return "Compares the unread books you own, for a mood if you like."
        case .recommendations: return "Picks from your library, and new books you might like."
        case .tags: return "What a book is like, on its page."
        }
    }

    /// The server's switches this one stands for: Ask is a conversation and single questions
    /// there, What to Read Next has its moods apart.
    var together: Set<AIFeature> {
        switch self {
        case .ask: return [.ask, .talk]
        case .nextRead: return [.nextRead, .mood]
        default: return [self]
        }
    }
    /// Has no switch of its own.
    var isPart: Bool { self == .talk || self == .mood }

    /// The tool this one is opened from: off without it.
    var parent: AIFeature? {
        switch self {
        case .connections: return .who
        case .wordPractice: return .words
        default: return nil
        }
    }
}

/// GET and PUT /api/v1/ai/switches. A tool the server doesn't name is on.
struct AISwitches: Codable, Equatable {
    var enabled = true
    var features: [String: Bool] = [:]

    /// The tool's own switch, whatever the master says.
    func chosen(_ feature: AIFeature) -> Bool { features[feature.rawValue] ?? true }

    /// The server names every tool it has. The newest is offered only once it does, as the app
    /// can be ahead of it; the others are older than the list.
    func known(_ feature: AIFeature) -> Bool { !Self.newest.contains(feature) || features[feature.rawValue] != nil }
    static let newest: Set<AIFeature> = [.libraryAsk, .marginNotes, .clues, .world, .openQuestions, .stops]

    /// Whether the tool may show at all.
    func on(_ feature: AIFeature) -> Bool {
        enabled && known(feature) && chosen(feature) && (feature.parent.map(chosen) ?? true)
    }
}

/// The body of a PUT: only what changed.
struct AISwitchChange: Codable, Equatable {
    var enabled: Bool?
    var features: [String: Bool]?
    /// When each was flipped, by the same names, so one made offline can't undo a later one.
    var changedAt: [String: String]?

    var isEmpty: Bool { enabled == nil && (features ?? [:]).isEmpty }
}

/// What this device shows, and what it has still to tell the server.
struct AISwitchState: Codable, Equatable {
    private(set) var shown = AISwitches()
    private(set) var unsent = AISwitchChange()

    private static let master = "enabled"

    mutating func set(enabled: Bool, now: Date = Date()) {
        shown.enabled = enabled
        unsent.enabled = enabled
        unsent.changedAt = (unsent.changedAt ?? [:]).merging([Self.master: PlaceLogic.stamp(now)]) { $1 }
    }

    mutating func set(_ feature: AIFeature, _ on: Bool, now: Date = Date()) {
        shown.features[feature.rawValue] = on
        unsent.features = (unsent.features ?? [:]).merging([feature.rawValue: on]) { $1 }
        unsent.changedAt = (unsent.changedAt ?? [:]).merging([feature.rawValue: PlaceLogic.stamp(now)]) { $1 }
    }

    /// The server's answer. `sent` is what this device told it just before; anything changed here
    /// since then stays, and is sent next.
    mutating func apply(_ server: AISwitches, sent: AISwitchChange? = nil) {
        if let sent {
            let mine = unsent.changedAt ?? [:], theirs = sent.changedAt ?? [:]
            if unsent.enabled == sent.enabled, mine[Self.master] == theirs[Self.master] { unsent.enabled = nil }
            unsent.features = unsent.features?.filter { sent.features?[$0.key] != $0.value || mine[$0.key] != theirs[$0.key] }
        }
        unsent.changedAt = unsent.changedAt?.filter { $0.key == Self.master ? unsent.enabled != nil : unsent.features?[$0.key] != nil }
        if unsent.changedAt?.isEmpty == true { unsent.changedAt = nil }
        if unsent.features?.isEmpty == true { unsent.features = nil }
        shown = server
        if let mine = unsent.enabled { shown.enabled = mine }
        shown.features.merge(unsent.features ?? [:]) { $1 }
    }
}
