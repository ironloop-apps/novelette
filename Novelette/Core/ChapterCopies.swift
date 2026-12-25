import Foundation

/// Downloads are kept by chapter id, and where that is a place in the source's list it can name
/// another chapter once one is put in before it. So a copy keeps its own title, and when the list
/// has another one the server is asked which it is: the same text renamed, or another chapter.
extension OfflineStore {
    /// The list names this chapter otherwise than the copy held, and it hasn't been looked into yet.
    func isOutdated(_ listed: ChapterSummary) -> Bool {
        guard let copy = downloadIndex()[listed.id] else { return false }
        return copy.chapterTitle != listed.title && copy.listedAs != listed.title
    }

    /// Settles it: renamed, the copy takes the new title and the place in it stays; another chapter,
    /// it replaces the copy and the place goes. Throws, with all as it was, if the server can't say.
    func settleCopy(_ listed: ChapterSummary, using api: APIClient) async throws {
        guard let asked = chapter(listed.id) else { return }
        let fresh = try await api.openedChapter(listed.id, etag: asked.etag, record: false)
        // Deleted, or settled by someone else meanwhile.
        guard let kept = chapter(listed.id), kept.title == asked.title, kept.etag == asked.etag else { return }
        take(fresh, over: kept, listed: listed)
    }

    /// `fresh`: what the server has; nil when that is the copy's own text.
    func take(_ fresh: ChapterDetail?, over kept: ChapterDetail, listed: ChapterSummary? = nil) {
        var new = fresh ?? kept
        if fresh == nil, let listed {
            new.title = listed.title
            new.number = listed.number
        }
        new.nextChapter = new.nextChapter ?? kept.nextChapter
        if let fresh, !fresh.hasTextOf(kept) {
            new.nextChapter = fresh.nextChapter
            remove(folder: "positions", key: kept.id)
        }
        saveChapter(new)
        guard var entry = downloadIndex()[kept.id] else { return }
        entry.chapterTitle = new.title
        entry.number = new.number
        if let listed { entry.listedAs = listed.title }
        recordDownload(entry)
    }
}

extension ChapterDetail {
    func hasTextOf(_ other: ChapterDetail) -> Bool {
        if let mine = contentParagraphs, !mine.isEmpty { return mine == other.contentParagraphs }
        return (contentBlocks ?? []) == (other.contentBlocks ?? [])
    }
}
