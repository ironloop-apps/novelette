import Foundation

/// How long to leave between looks at the server for an answer being written: often at first, once
/// a minute after ten minutes, and further apart each time the server can't be reached.
struct AnswerPatience {
    static let longest: TimeInterval = 60
    private let since: Date
    private(set) var misses = 0

    init(since: Date = Date()) { self.since = since }

    func wait(_ often: TimeInterval, now: Date = Date()) -> TimeInterval {
        if now.timeIntervalSince(since) > 600 { return max(often, Self.longest) }
        return max(often, min(Self.longest, often * pow(2, Double(min(misses, 8)))))
    }

    mutating func reached() { misses = 0 }
    mutating func missed() { misses += 1 }
}

/// An answer that came just as its sheet was being closed: the sheet counts as open until it has
/// gone, so the answer would pass as seen and nothing would tell of it.
struct AnswerGlance {
    /// Less than this in front of the reader is not seen.
    static let shortest: TimeInterval = 2
    private var last: (id: String, at: Date)?

    /// It came with the sheet open.
    mutating func came(_ id: String, now: Date = Date()) { last = (id, now) }

    /// The sheet has gone. The answer to tell of after all, if there is one; once.
    mutating func closed(now: Date = Date()) -> String? {
        defer { last = nil }
        guard let last, now.timeIntervalSince(last.at) < Self.shortest else { return nil }
        return last.id
    }
}
