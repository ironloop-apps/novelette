import Foundation

/// What History's rows lead to. Foundation-only, for the unit tests.
enum HistoryLogic {
    /// `rows` newest first; `place`: where reading the novel goes on, as far as this device knows.
    static func resume(_ row: HistoryGroup, in rows: [HistoryGroup], place: String?) -> String? {
        let newest = rows.first { $0.novelId == row.novelId }?.id == row.id
        return newest ? place ?? row.lastChapterId : row.lastChapterId
    }

    /// Whether more pages follow, after the fresh first page was folded into the rows shown. Only the first
    /// page has been loaded (or the copy kept), or a failed load stopped the others: the answer says. Otherwise
    /// the pages loaded go on as they were.
    static func hasMore(afterMerge response: Bool?, pagesLoaded: Int, stopped: Bool, was: Bool) -> Bool {
        pagesLoaded <= 1 || stopped ? response ?? false : was
    }

    /// The rows a search leaves: every word of it is in the novel's title or in the name of the chapter
    /// last read that day, whatever its case and accents. Nothing typed leaves them all.
    static func matching(_ rows: [HistoryGroup], _ query: String) -> [HistoryGroup] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return rows }
        return rows.filter { row in
            let text = row.novelTitle + " " + (row.lastChapterTitle ?? "")
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}
