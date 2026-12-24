import Foundation

// The Timeline: for a book that jumps in time, its events in the order they happened, up to the
// reader's place. A book told in order has none, and the app says nothing about it.

/// GET /publications/{id}/timeline.
struct BookTimeline: Codable, Hashable {
    struct Event: Codable, Hashable, Identifiable {
        var id: String
        /// The time in the book's own words.
        var when: String?
        var text: String
        /// False where the book leaves open where this belongs.
        var sure: Bool?
        /// Where the book tells it.
        var position: Int?
        var section: String?
        var resourceId: String?
    }

    struct Here: Codable, Hashable {
        /// The event the section being read follows; "" is before all of them.
        var afterId: String?
        var when: String?
        var section: String?
    }

    /// timeline, in_order, writing, nothing_read or none.
    var status: String
    var events: [Event]?
    var here: Here?
    var model: String?

    var isReady: Bool { status == "timeline" && !(events ?? []).isEmpty }
}

enum TimelineLogic {
    enum Row: Hashable, Identifiable {
        case event(BookTimeline.Event)
        case here(BookTimeline.Here)

        var id: String {
            switch self {
            case .event(let event): return "event-" + event.id
            case .here: return "here"
            }
        }
    }

    /// The events in the order they happened, with the reader's own place among them.
    static func rows(_ timeline: BookTimeline) -> [Row] {
        var rows = (timeline.events ?? []).map(Row.event)
        guard let here = timeline.here else { return rows }
        let after = here.afterId ?? ""
        if after.isEmpty { return [.here(here)] + rows }
        guard let i = rows.firstIndex(where: { $0.id == "event-" + after }) else { return rows }
        rows.insert(.here(here), at: i + 1)
        return rows
    }

    /// "Eighteen years earlier", as the book has it but starting with a capital.
    static func when(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed.capitalizedFirst
    }

    /// Why there are no events to show.
    static func nothing(_ timeline: BookTimeline?) -> (title: String, text: String) {
        switch timeline?.status {
        case "writing", "timeline": return ("Still Being Written", "The Timeline is being put together. Look again in a while.")
        case "nothing_read": return ("Nothing Yet", "Finish the first chapter, and what happened when shows here.")
        case "none": return ("No Timeline Yet", "Your server hasn't looked at this book's Timeline yet.")
        default: return ("Nothing to Untangle", "So far this book is told in the order it happened.")
        }
    }

    static func spoken(_ row: Row) -> String {
        switch row {
        case .here(let here):
            return ["You are here", here.section, when(here.when)].compactMap { $0 }.joined(separator: ", ")
        case .event(let event):
            return [when(event.when), event.text, event.section.map { "Told in \($0)" }, event.sure == false ? "Its place is a guess" : nil]
                .compactMap { $0 }.joined(separator: ". ")
        }
    }
}
