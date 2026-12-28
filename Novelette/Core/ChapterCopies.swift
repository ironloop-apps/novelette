import Foundation

/// Downloads are kept by chapter id, and where that is a place in the source's list it can name
/// another chapter once one is put in before it. So a copy keeps its own title, and when the list
/// has another one, copies and places follow their chapter by title if it matches uniquely, and
/// otherwise the server is asked which it is: the same text renamed, or another chapter.
extension OfflineStore {
    /// Moves downloaded copies, their index entries, and saved reading positions to follow chapters
    /// whose ids shifted in `list`, using the same unique-title rule as `ReadMarks.apply`.
    /// Pre-build positions without a saved title (`title == nil`) are also moved if `previously`
    /// identifies the shifted chapter, or dropped if the id now holds another chapter.
    @discardableResult
    func followChapters(of novelId: String, in list: [ChapterSummary],
                        previously oldList: [ChapterSummary] = []) -> (removed: Set<String>, added: Set<String>) {
        guard !list.isEmpty else { return ([], []) }
        let byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byTitle = Dictionary(grouping: list, by: \.title)
        func uniqueDest(_ title: String) -> ChapterSummary? {
            guard let matches = byTitle[title], matches.count == 1 else { return nil }
            return matches[0]
        }

        let index = downloadIndex()
        let novelEntries = index.values.filter { $0.novelId == novelId }
        let entriesById = Dictionary(novelEntries.map { ($0.chapterId, $0) }, uniquingKeysWith: { a, _ in a })
        let oldById = Dictionary(oldList.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        // Two-phase move so chains like c1 -> c2 -> c3 never overwrite each other.
        var candidateCopyMoves: [(entry: DownloadEntry, dest: ChapterSummary)] = []
        for entry in novelEntries {
            let shifted = byId[entry.chapterId].map { $0.title != entry.chapterTitle && entry.listedAs != $0.title } ?? true
            guard shifted, let dest = uniqueDest(entry.chapterTitle), dest.id != entry.chapterId else { continue }
            candidateCopyMoves.append((entry, dest))
        }
        let stayingCopyIds = Set(novelEntries.map(\.chapterId)).subtracting(candidateCopyMoves.map(\.entry.chapterId))
        var claimedCopyIds = stayingCopyIds
        var movingCopies: [(entry: DownloadEntry, dest: ChapterSummary, detail: ChapterDetail)] = []
        for (entry, dest) in candidateCopyMoves {
            guard !claimedCopyIds.contains(dest.id), let detail = chapter(entry.chapterId) else { continue }
            claimedCopyIds.insert(dest.id)
            movingCopies.append((entry, dest, detail))
        }

        let movingCopyIds = Set(movingCopies.map(\.entry.chapterId))
        let copyDestIds = Set(movingCopies.map(\.dest.id))
        let vacatedCopies = movingCopyIds.subtracting(copyDestIds)
        let addedCopies = copyDestIds.subtracting(novelEntries.map(\.chapterId))

        let candidatePosIds = Set(oldList.map(\.id)).union(novelEntries.map(\.chapterId)).union(list.map(\.id))
        var existingPos: [String: Position] = [:]
        // The folder is listed once; only places that exist are read.
        for id in candidatePosIds.intersection(savedPositionIDs()) {
            if let pos = position(chapter: id) { existingPos[id] = pos }
        }

        var candidatePosMoves: [(from: String, to: String, position: Position)] = []
        var dropPosIds = Set<String>()
        var stayingPosIds = Set<String>()
        for (id, pos) in existingPos {
            guard let knownTitle = pos.title ?? oldById[id]?.title ?? entriesById[id]?.chapterTitle else {
                stayingPosIds.insert(id)
                continue
            }
            if byId[id]?.title == knownTitle {
                stayingPosIds.insert(id)
                continue
            }
            if let dest = uniqueDest(knownTitle), dest.id != id {
                var moved = pos
                if moved.title == nil { moved.title = knownTitle }
                candidatePosMoves.append((id, dest.id, moved))
            } else if entriesById[id] != nil && !movingCopyIds.contains(id) {
                stayingPosIds.insert(id)
            } else if pos.title == nil {
                dropPosIds.insert(id)
            } else {
                stayingPosIds.insert(id)
            }
        }

        var claimedPosIds = stayingPosIds
        var movingPositions: [(from: String, to: String, position: Position)] = []
        for move in candidatePosMoves {
            guard !claimedPosIds.contains(move.to) else {
                if existingPos[move.from]?.title == nil { dropPosIds.insert(move.from) }
                continue
            }
            claimedPosIds.insert(move.to)
            movingPositions.append(move)
        }
        let posDestIds = Set(movingPositions.map(\.to))
        let vacatedPositions = Set(movingPositions.map(\.from)).union(dropPosIds).subtracting(posDestIds)

        for id in vacatedCopies { deleteChapter(id) }
        for (entry, dest, var detail) in movingCopies {
            detail.id = dest.id
            detail.number = dest.number
            detail.lastReadAt = dest.lastReadAt ?? detail.lastReadAt
            detail.previousChapter = ReadMarks.neighbour(of: dest.id, forward: false, in: list)
                .map { ChapterNav(id: $0.id, title: $0.title, number: $0.number) }
            detail.nextChapter = ReadMarks.neighbour(of: dest.id, forward: true, in: list)
                .map { ChapterNav(id: $0.id, title: $0.title, number: $0.number) }
            saveChapter(detail)
            var movedEntry = entry
            movedEntry.chapterId = dest.id
            movedEntry.number = dest.number
            movedEntry.listedAs = dest.title
            recordDownload(movedEntry)
        }

        for id in vacatedPositions { remove(folder: "positions", key: id) }
        for (_, to, pos) in movingPositions { setPosition(pos, chapter: to) }

        return (vacatedCopies, addedCopies)
    }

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
        } else if var pos = position(chapter: kept.id), pos.title != nil {
            pos.title = new.title
            pos.etag = new.etag
            setPosition(pos, chapter: kept.id)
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
