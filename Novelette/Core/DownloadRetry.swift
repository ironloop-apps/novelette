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

    /// `tried`: how many times this chapter has failed, this one included.
    static func after(_ error: Error, tried: Int) -> DownloadRetry {
        switch error as? APIError {
        case .network, .notConfigured, .unauthorized: return .wait
        case .status(let code) where code == 408 || code == 425 || code == 429 || code >= 500:
            return tried < tries ? .later : .giveUp
        default: return .giveUp
        }
    }

    /// How long to wait before asking again when nothing says the connection is back.
    static func pause(waits: Int) -> TimeInterval { min(300, 15 * pow(2, Double(min(waits, 6)))) }
}
