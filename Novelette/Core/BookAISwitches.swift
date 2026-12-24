import Foundation

// Which of the server's AI book tools the reader has on. The server keeps the choices, so every
// device agrees; this device keeps a copy, and holds a change made offline until it can be sent.

/// One tool with its own switch. The raw value is the server's name for it.
enum AIFeature: String, CaseIterable, Codable, Hashable {
    case previously, who, connections, lost, ask, explain, words
    case afterword, series, year
    case nextRead, mood, recommendations, tags

    enum Group: String, CaseIterable, Identifiable {
        case reading = "While Reading", finished = "After a Book", choosing = "Choosing a Book"
        var id: String { rawValue }
        var features: [AIFeature] { AIFeature.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .previously, .who, .connections, .lost, .ask, .explain, .words: return .reading
        case .afterword, .series, .year: return .finished
        case .nextRead, .mood, .recommendations, .tags: return .choosing
        }
    }

    var title: String {
        switch self {
        case .previously: return "Previously On"
        case .who: return "Who's Who"
        case .connections: return "Character Connections"
        case .lost: return "I'm Lost"
        case .ask: return "Ask the Book"
        case .explain: return "Explain"
        case .words: return "Word Explanations"
        case .afterword: return "After the Last Page"
        case .series: return "The Story So Far"
        case .year: return "Year in Books Summary"
        case .nextRead: return "What to Read Next"
        case .mood: return "Pick by Mood"
        case .recommendations: return "Recommendations"
        case .tags: return "Tags and Content Notes"
        }
    }

    /// One plain line under the switch.
    var line: String {
        switch self {
        case .previously: return "Recaps of the parts you've finished."
        case .who: return "Everyone named so far, and Who Is This? on a selected name."
        case .connections: return "How the people in Who's Who know each other, and the Cast Map."
        case .lost: return "Explains the scene you're in: where, who, and what led here."
        case .ask: return "Answers questions from what you've read."
        case .explain: return "Explains a passage you select."
        case .words: return "What a saved word means in its sentence."
        case .afterword: return "The ending explained, once you've finished."
        case .series: return "Earlier books in a series, before you start the next."
        case .year: return "A few written lines about your reading year."
        case .nextRead: return "Compares the unread books you own."
        case .mood: return "Finds a book in your library for a mood."
        case .recommendations: return "Picks from your library, and new books you might like."
        case .tags: return "What a book is like, on its page."
        }
    }

    /// The tool this one is opened from: off without it.
    var parent: AIFeature? { self == .connections ? .who : nil }
}

/// GET and PUT /api/v1/ai/switches. A tool the server doesn't name is on.
struct AISwitches: Codable, Equatable {
    var enabled = true
    var features: [String: Bool] = [:]

    /// The tool's own switch, whatever the master says.
    func chosen(_ feature: AIFeature) -> Bool { features[feature.rawValue] ?? true }

    /// Whether the tool may show at all.
    func on(_ feature: AIFeature) -> Bool {
        enabled && chosen(feature) && (feature.parent.map(chosen) ?? true)
    }
}

/// The body of a PUT: only what changed.
struct AISwitchChange: Codable, Equatable {
    var enabled: Bool?
    var features: [String: Bool]?

    var isEmpty: Bool { enabled == nil && (features ?? [:]).isEmpty }
}

/// What this device shows, and what it has still to tell the server.
struct AISwitchState: Codable, Equatable {
    private(set) var shown = AISwitches()
    private(set) var unsent = AISwitchChange()

    mutating func set(enabled: Bool) {
        shown.enabled = enabled
        unsent.enabled = enabled
    }

    mutating func set(_ feature: AIFeature, _ on: Bool) {
        shown.features[feature.rawValue] = on
        unsent.features = (unsent.features ?? [:]).merging([feature.rawValue: on]) { $1 }
    }

    /// The server's answer. `sent` is what this device told it just before; anything changed here
    /// since then stays, and is sent next.
    mutating func apply(_ server: AISwitches, sent: AISwitchChange? = nil) {
        if let sent {
            if unsent.enabled == sent.enabled { unsent.enabled = nil }
            unsent.features = unsent.features?.filter { sent.features?[$0.key] != $0.value }
        }
        if unsent.features?.isEmpty == true { unsent.features = nil }
        shown = server
        if let mine = unsent.enabled { shown.enabled = mine }
        shown.features.merge(unsent.features ?? [:]) { $1 }
    }
}
