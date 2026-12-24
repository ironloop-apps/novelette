import Foundation

/// What a chapter download that didn't work does next. Only one the server refuses for good, or
/// that fails time after time, is given up and listed as failed; the rest go on by themselves.
enum DownloadRetry: Equatable {
    /// No connection, or no server at the end of it: every other chapter would fail the same way,
    /// so they all wait.
    case wait
    /// The source or the server stumbled over this one: again, after the others.
    case later
    case giveUp

    static let tries = 3
    /// No answer in time says less about the chapter than a refusal does.
    static let timeoutTries = 6

    /// `tried`: how many times this chapter has failed, this one included.
    static func after(_ error: Error, tried: Int) -> DownloadRetry {
        switch error as? APIError {
        case .timedOut?: return tried < timeoutTries ? .later : .giveUp
        // A 403 is the server's for every chapter: a sign-in in front of it, or a key without rights.
        case .network, .notConfigured, .unauthorized, .status(403): return .wait
        case .status(let code) where code == 408 || code == 425 || code == 429 || code >= 500:
            return tried < tries ? .later : .giveUp
        default: return .giveUp
        }
    }

    /// One slow chapter goes behind the others; when the next is as slow, it is the connection or
    /// the server, and all of them wait.
    static func pauses(timeoutsInARow: Int) -> Bool { timeoutsInARow > 1 }

    /// How long to wait before asking again when nothing says the connection is back.
    static func pause(waits: Int) -> TimeInterval { min(300, 15 * pow(2, Double(min(waits, 6)))) }
}
