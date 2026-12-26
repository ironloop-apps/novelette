import Foundation

/// What a chapter download that didn't work does next. Only one the server refuses for good, or
/// that fails time after time, is given up and listed as failed; the rest go on by themselves.
enum DownloadRetry: Equatable {
    /// No connection, or no server at the end of it: every other chapter would fail the same way,
    /// so they all wait.
    case wait
    /// The source or the server stumbled over this one: again, a little later.
    case later
    case giveUp

    static let tries = 3
    /// No answer in time says less about the chapter than a refusal does.
    static let timeoutTries = 6

    /// Whether the chapter may not be what is wrong: then the server is asked whether it is there.
    static func isUnclear(_ error: Error) -> Bool {
        switch error as? APIError {
        case .timedOut?: return true
        case .status(let code): return code >= 500
        default: return false
        }
    }

    /// `tried`: how many times this chapter has failed, this one included. `serverThere`: false for
    /// a server that is down, which costs no chapter a try.
    static func after(_ error: Error, tried: Int, serverThere: Bool = true) -> DownloadRetry {
        if isUnclear(error), !serverThere { return .wait }
        switch error as? APIError {
        case .timedOut?: return tried < timeoutTries ? .later : .giveUp
        // A 403 is the server's for every chapter: a sign-in in front of it, or a key without rights.
        case .network, .notConfigured, .unauthorized, .status(403): return .wait
        case .status(let code) where isStumble(code): return tried < tries ? .later : .giveUp
        default: return .giveUp
        }
    }

    private static func isStumble(_ code: Int) -> Bool { code == 408 || code == 425 || code == 429 || code >= 500 }

    /// The same for one of a chapter's pictures. They come from anywhere, so a refusal is about the
    /// one picture, a 403 too, and a slow one gets no more tries than any other.
    static func picture(_ error: Error, tried: Int, serverThere: Bool = true) -> DownloadRetry {
        if isUnclear(error), !serverThere { return .wait }
        switch error as? APIError {
        case .timedOut?: return tried < tries ? .later : .giveUp
        case .network?: return .wait
        case .status(let code)? where isStumble(code): return tried < tries ? .later : .giveUp
        default: return .giveUp
        }
    }

    /// How many go before one that is tried again: enough to get on with, and still about where it
    /// was, as the next chapter to read is the one missed most.
    static let letPass = 2

    /// How long to wait before asking again when nothing says the connection is back.
    static func pause(waits: Int) -> TimeInterval { min(300, 15 * pow(2, Double(min(waits, 6)))) }
}
