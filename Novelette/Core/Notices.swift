import Foundation

/// Something just done, or that didn't work, said at the foot of the screen for a few seconds, with a way
/// to take it back where there is one. An alert would ask for a tap to say that all is well.
struct ShownNotice: Identifiable {
    let id = UUID()
    var text: String
    var undo: (() -> Void)?

    /// How long it stays: long enough to be read, and longer where there is something to tap.
    var seconds: Double {
        let words = text.split(separator: " ").count
        let toRead = min(8, max(3, 1.5 + Double(words) * 0.3))
        return undo == nil ? toRead : max(7, toRead)
    }

    /// `assisted`: by VoiceOver or a switch it takes longer to get to its button.
    func seconds(assisted: Bool) -> Double { assisted && undo != nil ? 30 : seconds }
}

/// What there is to say, one at a time. While it is `quiet` (a chapter or a book is open, or nobody is
/// looking) nothing is shown, and what comes in the meantime waits.
struct NoticeLine {
    private(set) var shown: ShownNotice?
    private(set) var waiting: [ShownNotice] = []
    private var since = Date.distantPast
    /// More than this is no news any more by the time a book is closed.
    static let most = 3
    /// One that was up for less than this hasn't been read.
    static let glimpse: TimeInterval = 1.2

    /// It is about what was done last, so it takes the place of the one on show, unless that one has only
    /// just come: two can arrive together.
    mutating func say(_ notice: ShownNotice, quiet: Bool, at now: Date = Date()) {
        if quiet || (shown != nil && now.timeIntervalSince(since) < Self.glimpse) {
            waiting.removeAll { $0.text == notice.text }
            waiting = (waiting + [notice]).suffix(Self.most)
        } else {
            show(notice, now)
        }
    }

    /// Something was opened over the page, or closed.
    mutating func turned(quiet: Bool, at now: Date = Date()) {
        if quiet {
            // Taken away before it could be read: once more afterwards.
            if let shown, now.timeIntervalSince(since) < Self.glimpse { waiting = ([shown] + waiting).suffix(Self.most) }
            shown = nil
            // What was read meanwhile would be taken back with it.
            for i in waiting.indices { waiting[i].undo = nil }
        } else if shown == nil, !waiting.isEmpty {
            show(waiting.removeFirst(), now)
        }
    }

    /// Its time is over, or it was answered.
    mutating func over(_ id: UUID, quiet: Bool, at now: Date = Date()) {
        guard shown?.id == id else { return }
        shown = nil
        turned(quiet: quiet, at: now)
    }

    private mutating func show(_ notice: ShownNotice, _ now: Date) {
        shown = notice
        since = now
    }
}

/// Where the bar stands.
enum NoticePlace {
    /// How far a keyboard at the foot of the window reaches above its safe area. `keyboard`: in the window's
    /// own coordinates. One that floats, or has gone below the edge, is not in the way.
    static func lift(keyboard: CGRect, window: CGRect, inset: CGFloat) -> CGFloat {
        guard keyboard.height > 0, keyboard.maxY >= window.maxY - 1 else { return 0 }
        return max(0, window.maxY - keyboard.minY - inset)
    }
}
