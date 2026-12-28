import Foundation

// What a book's ••• menu lists, on its page and in its reader, and the AI tools its page shows
// in one strip. Every action there is for the book is listed, in three groups, as Books does, and
// what is listed opens: one with nothing to show yet says why. What needs a place in the book waits
// until the book has been begun. Foundation-only, so it
// is unit tested in NoveletteTests/Portable.

/// One thing that can be done with a book. The raw value is the end of its accessibility
/// identifier ("book.<raw>" in the menu, "bookdetail.<raw>" in the page's strip).
enum BookAction: String, CaseIterable, Hashable, Identifiable {
    // Reading
    case read, goTo, find
    // Understand (AI)
    case catchUp, who, castMap, timeline, world, ask, explanation, theories, afterword
    // Other books (AI)
    case similar
    // Book
    case finish, unfinish, startOver
    case download, updateOffline, retryOffline, cancelOffline, removeOffline

    var id: String { rawValue }

    /// The AI switches it goes with, any one of them; none for what isn't AI.
    var features: Set<AIFeature> {
        switch self {
        case .catchUp: return CatchUpLogic.features
        case .who: return [.who]
        case .castMap: return [.connections]
        case .timeline: return [.timeline]
        case .world: return [.world]
        case .ask: return AIFeature.ask.together
        case .explanation: return [.explain]
        case .theories: return [.theories]
        case .afterword: return [.afterword, .clues]
        case .similar: return [.recommendations]
        default: return []
        }
    }

    /// Asks about the book as far as it has been read: only once it has been begun.
    var needsPlace: Bool {
        switch self {
        case .find, .who, .castMap, .timeline, .world, .ask, .theories: return true
        default: return false
        }
    }

    /// The menu's words. `started`: Read or Continue Reading. `again`: read to its end, and begun anew.
    func title(started: Bool, again: Bool = false) -> String {
        switch self {
        case .read: return again ? "Read Again" : started ? "Continue Reading" : "Read"
        case .goTo: return "Go To"
        case .find: return "Find in Book"
        case .catchUp: return "Catch Up"
        case .who: return "People"
        case .castMap: return "Cast Map"
        case .timeline: return "Timeline"
        case .world: return "How This World Works"
        case .ask: return "Ask"
        case .explanation: return "Explanation"
        case .theories: return "My Theories"
        case .afterword: return "After the Last Page"
        case .similar: return "More Like This"
        case .finish: return "Mark as Finished"
        case .unfinish: return "Undo Finished"
        case .startOver: return "Start From Beginning"
        case .download: return "Download for Offline"
        case .updateOffline: return "Update Offline Copy"
        case .retryOffline: return "Retry Offline Download"
        case .cancelOffline: return "Cancel Offline Download"
        case .removeOffline: return "Remove Offline Copy"
        }
    }

    /// SF Symbol.
    var icon: String {
        switch self {
        case .read: return "book"
        case .goTo: return "list.bullet"
        case .find: return "text.magnifyingglass"
        case .catchUp: return "signpost.right"
        case .who: return "person.2"
        case .castMap: return "point.3.connected.trianglepath.dotted"
        case .timeline: return "calendar.day.timeline.left"
        case .world: return "globe"
        case .ask: return "bubble.left.and.bubble.right"
        case .explanation: return "text.bubble"
        case .theories: return "lightbulb"
        case .afterword: return "text.book.closed"
        case .similar: return "books.vertical"
        case .finish: return "checkmark.circle"
        case .unfinish: return "arrow.uturn.backward"
        case .startOver: return "arrow.counterclockwise"
        case .download: return "arrow.down.circle"
        case .updateOffline, .retryOffline: return "arrow.clockwise"
        case .cancelOffline: return "xmark"
        case .removeOffline: return "trash"
        }
    }

    /// Takes something away: shown in red.
    var destructive: Bool { self == .unfinish || self == .startOver || self == .removeOffline }
}

/// The menu's groups, in order.
enum BookActionGroup: String, CaseIterable, Hashable {
    case reading, understand, more, book
}

struct BookActionSection: Equatable, Identifiable {
    var group: BookActionGroup
    var actions: [BookAction]
    var id: String { group.rawValue }
}

/// The book's copy on this device.
enum BookOfflineState: Equatable {
    /// None, and none on the way.
    case none
    case downloading
    case failed
    /// Here, of the book as it is now.
    case current
    /// Here, of an older version of the book.
    case outdated

    /// Whether the book being read is fetched to this device without being asked for: once it is
    /// begun, and not after the person removed or stopped it.
    func keepsItself(on: Bool, begun: Bool, finished: Bool, declined: Bool) -> Bool {
        on && begun && !finished && !declined && (self == .none || self == .outdated)
    }
}

/// What is known about the book where the menu is opened.
struct BookActionFacts: Equatable {
    enum Context: Equatable {
        /// The book's own page: the place is the saved one.
        case bookPage
        /// Over the page being read: the place is the reader's own.
        case reader
    }

    var context: Context
    /// The AI tools that may show: their switch, the one for all of them, and the server's.
    var ai: Set<AIFeature> = []
    /// Begun: there is a place to ask about. Always so in the reader.
    var started = false
    var finished = false
    /// The reader has turned past the last page (After the Last Page opens there too).
    var atEnd = false
    /// A later volume with earlier ones to catch up on.
    var inSeries = false
    var hasContents = false
    /// The book jumps in time and has a Timeline; a book told in order has none.
    var timelineReady = false
    /// What the book has explained of its world: hidden where it explains nothing.
    var world = WorldLogic.Offer.hidden
    /// It has raised questions, for Catch Up.
    var hasQuestions = false
    /// Somebody met so far is something to somebody: there is a Cast Map.
    var mapReady = false
    /// It was known as the page opened, so that the strip can have it beside People without moving anything.
    var mapKnown = false
    /// An explanation asked for in the reader came with its sheet closed, and nobody has opened it.
    var newExplanation = false
    var offline: BookOfflineState = .none
}

enum BookActions {
    /// The Understand group in its order.
    static let understanding: [BookAction] = [.catchUp, .who, .castMap, .timeline, .world, .ask, .explanation, .theories, .afterword]

    /// The menu, group by group; a group with nothing in it is left out.
    static func sections(_ facts: BookActionFacts) -> [BookActionSection] {
        let page = facts.context == .bookPage
        let begun = isBegun(facts)

        var reading: [BookAction] = []
        if page { reading.append(.read) }
        if facts.hasContents { reading.append(.goTo) }
        // Not AI: without the server's search the downloaded text is searched.
        if begun { reading.append(.find) }

        let understand = understanding.filter { shows($0, facts) }

        var book: [BookAction] = []
        if page {
            book.append(facts.finished ? .unfinish : .finish)
            if begun { book.append(.startOver) }
        } else if !facts.finished {
            // In the reader, Undo and Start From Beginning are the book page's: both move the
            // place the open page stands on.
            book.append(.finish)
        }
        switch facts.offline {
        case .downloading: book.append(.cancelOffline)
        case .failed: book.append(.retryOffline)
        case .none: book.append(.download)
        case .outdated: book.append(.updateOffline); if page { book.append(.removeOffline) }
        // Not under the open book: its pictures are read from the copy.
        case .current: if page { book.append(.removeOffline) }
        }

        return [BookActionSection(group: .reading, actions: reading),
                BookActionSection(group: .understand, actions: understand),
                BookActionSection(group: .more, actions: page && shows(.similar, facts) ? [.similar] : []),
                BookActionSection(group: .book, actions: book)].filter { !$0.actions.isEmpty }
    }

    static func offers(_ action: BookAction, _ facts: BookActionFacts) -> Bool { sections(facts).contains { $0.actions.contains(action) } }

    /// The book page's strip: the three most used first.
    /// Nothing before the book is begun, and nothing in the reader.
    static func strip(_ facts: BookActionFacts) -> [BookAction] {
        guard facts.context == .bookPage, facts.started else { return [] }
        // What only an answer from the server says there is comes last, or it would push the others aside.
        let order: [BookAction] = facts.mapKnown ? [.catchUp, .who, .castMap, .ask, .theories, .timeline, .world] : [.catchUp, .who, .ask, .theories, .timeline, .castMap, .world]
        // The menu says that it is still being written; a button here would only promise.
        // Read to its end, what to read after it is asked.
        return (facts.finished ? order + [.similar] : order).filter { shows($0, facts) && ($0 != .world || facts.world == .ready) }
    }

    private static func isBegun(_ facts: BookActionFacts) -> Bool {
        facts.context == .reader || facts.started || facts.finished
    }

    private static func shows(_ action: BookAction, _ facts: BookActionFacts) -> Bool {
        guard !action.features.isDisjoint(with: facts.ai) else { return false }
        if action.needsPlace, !isBegun(facts) { return false }
        switch action {
        // An unopened later volume has the ones before it to catch up on.
        case .catchUp:
            let earlier = facts.inSeries && facts.ai.contains(.series)
            guard isBegun(facts) else { return earlier }
            return earlier || !facts.ai.isDisjoint(with: [.previously, .lost]) || facts.hasQuestions && facts.ai.contains(.openQuestions)
        case .timeline: return facts.timelineReady
        case .world: return facts.world != .hidden
        case .castMap: return facts.mapReady
        case .explanation: return facts.newExplanation
        case .afterword: return facts.finished || facts.atEnd
        default: return true
        }
    }

    /// The spine position of a saved place, as the reader finds it when it opens there: by the
    /// section's file name (the book may have been imported again since), then by its id.
    static func position(of place: PublicationLocator?, in order: [PublicationReadingOrderItem]) -> Int? {
        guard let place else { return nil }
        if let href = place.href, let item = order.first(where: { $0.resource.href == href }) { return item.position }
        return order.first { $0.resource.id == place.resourceId }?.position
    }
}
