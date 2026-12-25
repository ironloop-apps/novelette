import Foundation

/// Why a web novel's chapter didn't come, in words a reader can do something with. The server passes
/// on what went wrong between it and the source; that is written for a log.
enum ChapterTrouble {
    static let offline = "You're offline, and this chapter isn't on this device."
    static let slow = "The source took too long to answer. It may work on another try."

    static func reason(_ error: Error) -> String {
        guard let error = error as? APIError else { return "It couldn't be loaded." }
        switch error {
        // No answer in time is not being offline: the connection may be fine and the source slow.
        case .timedOut: return slow
        case .network: return offline
        case .explained(_, let text): return source(text) ?? "The source couldn't be read right now."
        case .status(404): return "The server doesn't know this chapter any more. Its list may have changed."
        case .status(let code) where code >= 500: return "The server couldn't get this chapter right now (\(code))."
        default: return error.localizedDescription
        }
    }

    /// The same for a move to another source.
    static func move(_ error: Error) -> String {
        switch error as? APIError {
        // The one answer that comes before anything is moved.
        case .explained(502, let text)?:
            let why = source(text) ?? "The new source couldn't be read right now."
            return why.replacingOccurrences(of: "The source", with: "The new source")
                .replacingOccurrences(of: "this chapter", with: "this novel") + " Nothing was changed."
        // 504 and 524: what stands before the server stopped waiting, not the server.
        case .timedOut?, .status(504)?, .status(524)?: return "The new source is taking very long. The move may still go through: look at your Library in a few minutes."
        default: return error.localizedDescription
        }
    }

    /// What the server says of the source, translated; nil for what says nothing to a reader.
    static func source(_ text: String) -> String? {
        let said = text.lowercased()
        func has(_ words: String...) -> Bool { words.contains { said.contains($0) } }
        /// The answer's number as a number of its own, not part of an address.
        func code(_ n: Int...) -> Bool { n.contains { number in said.range(of: "(status|http|code)[^0-9a-z]{0,4}\(number)\\b", options: .regularExpression) != nil } }
        if has("no longer listed") { return "The source no longer lists this chapter." }
        if has("empty chapter") { return "The source sent an empty chapter." }
        if has("deadline exceeded", "timeout", "timed out", "gateway time", "context canceled") { return slow }
        if has("cloudflare", "flaresolverr", "challenge", "captcha", "forbidden") || code(403) {
            return "The source is keeping the server out right now. It often lets it in again later."
        }
        if has("too many requests") || code(429) { return "The source is being asked too often. Try again in a few minutes." }
        if has("not found") || code(404) { return "The source says this chapter isn't there." }
        if has("no such host", "connection refused", "connection reset", "eof", "service unavailable", "bad gateway", "internal server error") || code(500, 502, 503, 504) { return "The source is down right now." }
        return nil
    }
}
