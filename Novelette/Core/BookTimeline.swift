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
    static let foldThreshold = 10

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

    struct Period: Hashable, Identifiable {
        var id: String
        var title: String
        var rows: [Row]
        var containsHere: Bool

        var eventCount: Int {
            rows.reduce(0) { count, row in
                if case .event = row { return count + 1 }
                return count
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

    /// People from the glossary who appear in at least one timeline event, ordered by event count.
    static func people(in timeline: BookTimeline, from items: [PublicationWho.Item], upto: Int? = nil) -> [PublicationWho.Item] {
        let events = timeline.events ?? []
        guard !events.isEmpty, !items.isEmpty else { return [] }
        var counts: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        var itemByKey: [String: PublicationWho.Item] = [:]
        let named = WhoLogic.Mentioned(items, upto: upto)
        for (idx, event) in events.enumerated() {
            let hits = named.find(in: event.text)
            var seenInEvent: Set<String> = []
            for item in hits {
                let key = item.name.lowercased()
                guard seenInEvent.insert(key).inserted else { continue }
                counts[key, default: 0] += 1
                if firstSeen[key] == nil { firstSeen[key] = idx }
                if itemByKey[key] == nil { itemByKey[key] = item }
            }
        }
        return itemByKey.keys.sorted { a, b in
            let ca = counts[a, default: 0], cb = counts[b, default: 0]
            if ca != cb { return ca > cb }
            let fa = firstSeen[a, default: .max], fb = firstSeen[b, default: .max]
            if fa != fb { return fa < fb }
            return itemByKey[a]!.name.localizedStandardCompare(itemByKey[b]!.name) == .orderedAscending
        }.compactMap { itemByKey[$0] }
    }

    /// Rows filtered to events mentioning `person` (keeping "You Are Here" in its chronological place).
    static func rows(_ timeline: BookTimeline, person: PublicationWho.Item?) -> [Row] {
        let all = rows(timeline)
        guard let person else { return all }
        let named = WhoLogic.Mentioned([person])
        return all.filter { row in
            switch row {
            case .here: return true
            case .event(let event):
                return !named.find(in: event.text).isEmpty
            }
        }
    }

    /// Folds long timelines into chronological periods; returns empty when short enough to stay flat.
    static func periods(_ rows: [Row], foldAbove: Int = foldThreshold) -> [Period] {
        let eventIndices = rows.indices.filter { if case .event = rows[$0] { return true }; return false }
        guard eventIndices.count >= foldAbove else { return [] }

        // Group consecutive events sharing the same non-empty `when` into runs, carrying any
        // adjacent `.here` row inside its chronological spot.
        var runs: [[Row]] = []
        var leadingHere: Row?
        for row in rows {
            switch row {
            case .here:
                if runs.isEmpty { leadingHere = row }
                else { runs[runs.count - 1].append(row) }
            case .event(let event):
                let key = normalizedWhen(event.when)
                if let lastRun = runs.last,
                   let prevEvent = lastRun.compactMap({ if case .event(let e) = $0 { return e }; return nil }).last,
                   !key.isEmpty, normalizedWhen(prevEvent.when) == key {
                    runs[runs.count - 1].append(row)
                } else {
                    var next: [Row] = []
                    if let here = leadingHere {
                        next.append(here)
                        leadingHere = nil
                    }
                    next.append(row)
                    runs.append(next)
                }
            }
        }
        if let leadingHere {
            if runs.isEmpty { runs.append([leadingHere]) }
            else { runs[0].insert(leadingHere, at: 0) }
        }

        func countEvents(in slice: [Row]) -> Int {
            slice.reduce(0) { total, r in
                if case .event = r { return total + 1 }
                return total
            }
        }

        // Use the `when` runs directly when they already form balanced periods; otherwise chunk evenly.
        let buckets: [[Row]]
        let runSizes = runs.map(countEvents)
        if runs.count >= 2 && runs.count <= 8 && runSizes.allSatisfy({ $0 >= 2 && $0 <= 8 }) {
            buckets = runs
        } else {
            let totalEvents = eventIndices.count
            let periodCount = max(2, min(6, (totalEvents + 4) / 5))
            let target = (totalEvents + periodCount - 1) / periodCount
            var grouped: [[Row]] = []
            var current: [Row] = []
            var currentCount = 0
            for (idx, run) in runs.enumerated() {
                let runCount = runSizes[idx]
                let remainingEvents = totalEvents - (grouped.reduce(0) { $0 + countEvents(in: $1) } + currentCount + runCount)
                current.append(contentsOf: run)
                currentCount += runCount
                let hasMoreRuns = idx < runs.count - 1
                // Avoid leaving a 1-event tail period at the end.
                if hasMoreRuns && currentCount >= target && remainingEvents >= 2 {
                    grouped.append(current)
                    current = []
                    currentCount = 0
                }
            }
            if !current.isEmpty { grouped.append(current) }
            buckets = grouped
        }

        guard buckets.count >= 2 else { return [] }
        return buckets.enumerated().map { idx, bucket in
            let hasHere = bucket.contains { if case .here = $0 { return true }; return false }
            let id = "period-\(idx)"
            return Period(id: id, title: periodTitle(for: bucket, index: idx), rows: bucket, containsHere: hasHere)
        }
    }

    private static func normalizedWhen(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func periodTitle(for rows: [Row], index: Int) -> String {
        let labels = rows.compactMap { row -> String? in
            guard case .event(let e) = row else { return nil }
            return when(e.when)
        }
        guard let first = labels.first else { return "Period \(index + 1)" }
        let distinct = labels.reduce(into: [String]()) { acc, label in
            if !acc.contains(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) { acc.append(label) }
        }
        if distinct.count <= 1 { return first }
        return "\(first) – \(distinct.last!)"
    }

    /// "Eighteen years earlier", as the book has it but starting with a capital.
    static func when(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed.capitalizedFirst
    }

    /// What to say when the section being read opens somewhere else in time than the one before it
    /// left off: "Eighteen years earlier". nil where the story simply goes on, and where the book
    /// doesn't say when it is and it isn't earlier either.
    static func opening(_ timeline: BookTimeline?) -> String? {
        guard let timeline, timeline.isReady, let here = timeline.here, let events = timeline.events,
              let last = events.compactMap(\.position).max() else { return nil }
        // What the section before told: going on from any of it is no jump.
        let told = events.indices.filter { events[$0].position == last }
        let after = here.afterId ?? ""
        guard !told.contains(where: { events[$0].id == after }), let first = told.first else { return nil }
        guard after.isEmpty || events.contains(where: { $0.id == after }) else { return nil }
        if let text = when(here.when) {
            return told.contains { normalizedWhen(events[$0].when) == normalizedWhen(here.when) } ? nil : text
        }
        let at = events.firstIndex { $0.id == after } ?? -1
        return at < first ? "Earlier" : nil
    }

    /// Why there are no events to show.
    static func nothing(_ timeline: BookTimeline?) -> (title: String, text: String) {
        switch timeline?.status {
        case "writing", "timeline": return ("Still Being Written", "The Timeline is being put together. Look again in a while.")
        case "nothing_read": return ("Nothing Yet", "Finish the first chapter, and what happened when shows here.")
        case "none": return ("No Timeline Yet", "This book's Timeline hasn't been made yet.")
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

/// When to ask where a section opens in time. The server answers once a page or so of it has been
/// read, and later than a few pages in the line would come out of nowhere.
struct OpeningReach: Equatable {
    /// Characters into the section: the server needs 1,500 of them. Asked again a little later, as the
    /// two may count differently.
    static let steps = [1_600.0, 3_500.0]
    static let latest = 9_000.0

    private var position: Int?
    private var asked = 0
    private var told: Set<Int> = []

    mutating func next(position now: Int, at: Double) -> Bool {
        if now != position { (position, asked) = (now, 0) }
        guard !told.contains(now), at <= Self.latest else { return false }
        let due = Self.steps.filter { $0 <= at }.count
        guard due > asked else { return false }
        asked = due
        return true
    }

    /// It has been said: once is enough.
    mutating func said(_ position: Int) { told.insert(position) }
    /// It couldn't be asked: the next page asks again.
    mutating func missed() { asked = 0 }
}
