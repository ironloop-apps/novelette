import Foundation

// What a book's ••• menu lists, on its page and in its reader, and the AI tools its page shows
// in one strip. Every action there is for the book is listed, in three groups, as Books does;
// one that needs a place in the book waits until the book has been begun. Foundation-only, so it
// is unit tested in NoveletteTests/Portable.

/// One thing that can be done with a book. The raw value is the end of its accessibility
/// identifier ("book.<raw>" in the menu, "bookdetail.<raw>" in the page's strip).
enum BookAction: String, CaseIterable, Hashable, Identifiable {
    // Reading
    case read, goTo, find
    // Understand (AI)
    case before, previously, lost, who, cast, timeline, ask, talk, theories, afterword, series
    // Book
    case finish, unfinish, startOver
    case download, updateOffline, retryOffline, cancelOffline, removeOffline

    var id: String { rawValue }

    /// The AI switch it goes with; nil for what isn't AI.
    var feature: AIFeature? {
        switch self {
        case .before: return .before
        case .previously: return .previously
        case .lost: return .lost
        case .who: return .who
        case .cast: return .connections
        case .timeline: return .timeline
        case .ask: return .ask
        case .talk: return .talk
        case .theories: return .theories
        case .afterword: return .afterword
        case .series: return .series
        default: return nil
        }
    }

    /// Asks about the book as far as it has been read: only once it has been begun.
    var needsPlace: Bool {
        switch self {
        case .find, .previously, .lost, .who, .cast, .timeline, .ask, .talk, .theories: return true
        default: return false
        }
    }

    /// The menu's words. `started`: Read or Continue Reading.
    func title(started: Bool) -> String {
        switch self {
        case .read: return started ? "Continue Reading" : "Read"
        case .goTo: return "Go To"
        case .find: return "Find in Book"
        case .before: return "Before You Start"
        case .previously: return "Previously On"
        case .lost: return "I'm Lost"
        case .who: return "Who's Who"
        case .cast: return "Cast Map"
        case .timeline: return "Timeline"
        case .ask: return "Ask the Book"
        case .talk: return "Talk About the Book"
        case .theories: return "My Theories"
        case .afterword: return "After the Last Page"
        case .series: return "Story So Far"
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

    /// On a button of the page's strip, where room is short.
    var shortTitle: String { self == .talk ? "Talk About It" : title(started: true) }

    /// SF Symbol.
    var icon: String {
        switch self {
        case .read: return "book"
        case .goTo: return "list.bullet"
        case .find: return "text.magnifyingglass"
        case .before: return "sparkles.rectangle.stack"
        case .previously: return "clock.arrow.circlepath"
        case .lost: return "signpost.right"
        case .who: return "person.2"
        case .cast: return "point.3.connected.trianglepath.dotted"
        case .timeline: return "calendar.day.timeline.left"
        case .ask: return "text.bubble"
        case .talk: return "bubble.left.and.bubble.right"
        case .theories: return "lightbulb"
        case .afterword: return "text.book.closed"
        case .series: return "books.vertical"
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
    case reading, understand, book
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
    /// Find in Book's server is there.
    var findAvailable = false
    /// The server answers Before You Start.
    var beforeAvailable = true
    /// There are names with ties to map.
    var castReady = false
    /// The book jumps in time and has a Timeline; a book told in order has none.
    var timelineReady = false
    /// I'm Lost has a button of its own in the reader's bar (iPad).
    var lostInBar = false
    var offline: BookOfflineState = .none
}

enum BookActions {
    /// The Understand group in its order.
    static let understanding: [BookAction] = [.before, .previously, .lost, .who, .cast, .timeline, .ask, .talk, .theories, .afterword, .series]

    /// The menu, group by group; a group with nothing in it is left out.
    static func sections(_ facts: BookActionFacts) -> [BookActionSection] {
        let page = facts.context == .bookPage
        let begun = isBegun(facts)

        var reading: [BookAction] = []
        if page { reading.append(.read) }
        if facts.hasContents { reading.append(.goTo) }
        if facts.findAvailable, begun { reading.append(.find) }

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
                BookActionSection(group: .book, actions: book)].filter { !$0.actions.isEmpty }
    }

    /// The book page's strip: the three most used first, then the tools that were there before.
    /// Nothing before the book is begun, and nothing in the reader.
    static func strip(_ facts: BookActionFacts) -> [BookAction] {
        guard facts.context == .bookPage, facts.started else { return [] }
        return [.previously, .who, .ask, .talk, .timeline, .theories].filter { shows($0, facts) }
    }

    private static func isBegun(_ facts: BookActionFacts) -> Bool {
        facts.context == .reader || facts.started || facts.finished
    }

    private static func shows(_ action: BookAction, _ facts: BookActionFacts) -> Bool {
        guard let feature = action.feature, facts.ai.contains(feature) else { return false }
        if action.needsPlace, !isBegun(facts) { return false }
        switch action {
        case .before: return facts.context == .bookPage && !isBegun(facts) && facts.beforeAvailable
        case .lost: return !facts.lostInBar
        case .cast: return facts.castReady
        case .timeline: return facts.timelineReady
        case .afterword: return facts.finished || facts.atEnd
        case .series: return facts.inSeries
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
