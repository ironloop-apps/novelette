import Foundation

// "Ask the Book" and "Explain" wire models and pure rules, kept Foundation-only so they
// are unit tested in NoveletteTests/Portable without Xcode.

/// POST /publications/{id}/ask, GET /asks/{id}, GET /publications/{id}/asks.
struct BookAnswer: Codable, Hashable, Identifiable {
    struct Citation: Codable, Hashable, Identifiable {
        var number: Int
        var position: Int?
        var sectionLabel: String?
        var snippet: String?
        var locator: PublicationLocator?
        var score: Double?

        var id: Int { number }
    }

    var id: String
    var publicationId: String?
    var question: String
    var status: String
    var answer: String?
    var citations: [Citation]?
    var model: String?
    var error: String?
    var createdAt: String?
    var answeredAt: String?
}

/// POST /publications/{id}/explain, GET /explains/{id}.
struct BookExplanation: Codable, Hashable, Identifiable {
    var id: String
    var publicationId: String?
    var position: Int?
    var selectedText: String
    var status: String
    var explanation: String?
    var model: String?
    var error: String?
    var cached: Bool?
    var createdAt: String?
    var answeredAt: String?
}

enum AskLogic {
    static let maxQuestionLength = 500
    static let maxSelectionLength = 1500

    enum Segment: Equatable, Hashable {
        case text(String)
        case citation(Int)
    }

    /// Any status other than "done" or "failed" is treated as still pending.
    static func isPending(_ status: String) -> Bool {
        switch status.lowercased() {
        case "done", "failed": return false
        default: return true
        }
    }

    /// Oldest first by `createdAt`, preserving original order on ties.
    static func sorted(_ items: [BookAnswer]) -> [BookAnswer] {
        items.enumerated().sorted { a, b in
            let da = RecapLogic.date(a.element.createdAt)
            let db = RecapLogic.date(b.element.createdAt)
            switch (da, db) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let sa = a.element.createdAt ?? ""
                let sb = b.element.createdAt ?? ""
                if sa != sb { return sa < sb }
                return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Trims whitespace and accepts 1...500 characters; returns nil otherwise.
    static func validate(_ question: String) -> String? {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxQuestionLength else { return nil }
        return trimmed
    }

    /// Trims whitespace and clamps a selected passage to at most 1500 characters.
    static func clampSelection(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxSelectionLength else { return trimmed }
        return String(trimmed.prefix(maxSelectionLength))
    }

    /// Formats a passage as a quoted prefix for "Ask More", leaving room to type a question.
    static func draftWithPassage(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        let limit = max(80, maxQuestionLength - 150)
        let snippet: String
        if collapsed.count <= limit {
            snippet = collapsed
        } else {
            let head = collapsed.prefix(limit - 1)
            if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > limit / 2 {
                snippet = String(head[..<space]) + "…"
            } else {
                snippet = String(head) + "…"
            }
        }
        return "“\(snippet)” "
    }

    static func errorMessage(status code: Int) -> String {
        switch code {
        case 400: return "That request wasn't valid."
        case 404: return "This book isn't available right now."
        case 429: return "Too many questions this hour. Try again later."
        case 501: return "Ask the Book isn't turned on."
        default: return "Couldn't answer right now."
        }
    }

    static func attribution(_ model: String?) -> String {
        if let name = RecapLogic.modelName(model) { return "Answered by AI · \(name)" }
        return "Answered by AI"
    }

    /// Splits an answer into text and citation markers (`[1]`, `[1][2]`, `[1, 2]`),
    /// leaving unknown numbers and ordinary bracketed text untouched.
    static func segments(answer: String, citations: [BookAnswer.Citation]) -> [Segment] {
        guard !answer.isEmpty else { return [] }
        let known = Set(citations.map(\.number))
        var result: [Segment] = []

        func appendText(_ s: String) {
            guard !s.isEmpty else { return }
            if case .text(let prev)? = result.last {
                result[result.count - 1] = .text(prev + s)
            } else {
                result.append(.text(s))
            }
        }

        var cursor = answer.startIndex
        while cursor < answer.endIndex {
            guard let open = answer[cursor...].firstIndex(of: "[") else {
                appendText(String(answer[cursor...]))
                break
            }
            if open > cursor {
                appendText(String(answer[cursor..<open]))
            }
            let afterOpen = answer.index(after: open)
            var scan = afterOpen
            var foundClose: String.Index?
            var nestedOpen: String.Index?
            while scan < answer.endIndex {
                let ch = answer[scan]
                if ch == "[" {
                    nestedOpen = scan
                    break
                }
                if ch == "]" {
                    foundClose = scan
                    break
                }
                scan = answer.index(after: scan)
            }
            if let nestedOpen {
                appendText(String(answer[open..<nestedOpen]))
                cursor = nestedOpen
                continue
            }
            guard let close = foundClose else {
                appendText(String(answer[open...]))
                break
            }
            let inner = answer[afterOpen..<close]
            let numbers = parseCitationList(inner, known: known)
            if let numbers {
                for n in numbers { result.append(.citation(n)) }
            } else {
                appendText(String(answer[open...close]))
            }
            cursor = answer.index(after: close)
        }
        return result
    }

    private static func parseCitationList(_ inner: Substring, known: Set<Int>) -> [Int]? {
        let parts = inner.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isNumber), let n = Int(part), known.contains(n) else {
                return nil
            }
            nums.append(n)
        }
        return nums
    }
}
