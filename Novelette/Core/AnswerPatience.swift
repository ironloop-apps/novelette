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
