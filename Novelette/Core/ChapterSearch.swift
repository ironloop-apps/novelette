import Foundation

/// Finding a chapter in a long list by its number or by words of its title.
enum ChapterSearch {
    /// A number finds the chapter with it first, then those it is the beginning of; words must all
    /// be in the title. The list's own order is kept otherwise.
    static func find(_ term: String, in list: [ChapterSummary]) -> [ChapterSummary] {
        let words = term.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return list }
        // "ch 312" and "chapter 312" are the number.
        let named = words.count == 2 && ["ch", "ch.", "chapter"].contains(words[0].lowercased())
        let number = named ? words[1] : words.count == 1 ? words[0] : ""
        guard Double(number) != nil else { return list.filter { has(words, $0) } }
        let exact = list.filter { $0.number.chapterLabel == number }
        let ids = Set(exact.map(\.id))
        return exact + list.filter { !ids.contains($0.id) && ($0.number.chapterLabel.hasPrefix(number) || has([number], $0)) }
    }

    private static func has(_ words: [String], _ chapter: ChapterSummary) -> Bool {
        words.allSatisfy { chapter.title.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
