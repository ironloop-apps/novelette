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

    /// How a book now fetched should read here: a mark still waiting to be sent comes first.
    func applied(to book: Publication) -> Publication { applied(to: [book])[0] }

    /// Whether the server, asked again later, said no for good: the book is gone, or can't be
    /// marked. A key it refuses or an error of its own can pass.
    static func isRefused(_ error: Error) -> Bool {
        guard case .status(let code)? = error as? APIError else { return false }
        return (400..<500).contains(code) && ![401, 403, 408, 429].contains(code)
    }

    /// Whether a failure means "later" rather than "no": out of reach, or the server restarting or away.
    static func shouldWait(_ error: Error) -> Bool {
        if let error = error as? URLError { return error.code != .cancelled }
        switch error as? APIError {
        // 520 to 530: Cloudflare's own, for an origin that is away, slow or unreachable.
        case .status(let code): return code == 502 || code == 503 || code == 504 || (520...530).contains(code)
        case .network: return true
        default: return false
        }
    }
}
