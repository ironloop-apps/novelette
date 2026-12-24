import Foundation

/// Books marked finished, or not finished, while the server couldn't be reached: they count here at
/// once and are sent when it answers again.
struct FinishQueue: Codable, Equatable {
    private(set) var wanted: [String: Bool] = [:]
    var isEmpty: Bool { wanted.isEmpty }

    mutating func want(_ id: String, _ finished: Bool) { wanted[id] = finished }
    mutating func drop(_ id: String) { wanted[id] = nil }
    /// Sent; unless something else was asked for in the meantime.
    mutating func sent(_ id: String, _ finished: Bool) { if wanted[id] == finished { wanted[id] = nil } }

    /// The server's list, as it will be once these have been sent.
    func applied(to books: [Publication]) -> [Publication] {
        guard !isEmpty else { return books }
        return books.map { book in
            var book = book
            if let finished = wanted[book.id] { book.finished = finished }
            return book
        }
    }

    /// Whether a failure means "later" rather than "no": out of reach, or the server restarting.
    static func shouldWait(_ error: Error) -> Bool {
        if let error = error as? URLError { return error.code != .cancelled }
        switch error as? APIError {
        case .status(let code): return code == 502 || code == 503 || code == 504
        case .network: return true
        default: return false
        }
    }
}
