import Foundation
import Observation

/// Sequential chapter downloader. Each chapter is fetched without recording a read
/// (`record` is a server concept for the reader only) and written to the offline store.
@MainActor
@Observable
final class DownloadQueue {
    struct Job: Identifiable, Equatable, Codable {
        let id: String; let novelId: String; let title: String
        var novelTitle: String = ""; var number: Double = 0
    }

    private let store: OfflineStore
    @ObservationIgnored var api: APIClient?
    private(set) var queue: [Job] = [] { didSet { queuedIDs = Set(queue.map(\.id)) } }
    @ObservationIgnored private var queuedIDs = Set<String>()
    /// Downloaded chapter ids held in memory: checking the disk per chapter made long
    /// chapter lists slow to filter and scroll.
    private(set) var downloaded = Set<String>()
    private(set) var active: Job?
    private(set) var failed: [Job] = []
    /// Bumped after every completed chapter so views showing download badges refresh.
    private(set) var revision = 0
    private var worker: Task<Void, Never>?

    init(store: OfflineStore) {
        self.store = store
        downloaded = store.downloadedChapterIDs()
    }

    var pendingCount: Int { queue.count + (active == nil ? 0 : 1) }

    func isDownloaded(_ id: String) -> Bool { downloaded.contains(id) }
    func isQueued(_ id: String) -> Bool { active?.id == id || queuedIDs.contains(id) }

    func enqueue(_ chapters: [ChapterSummary], novelTitle: String = "") {
        for c in chapters where !downloaded.contains(c.id) && !isQueued(c.id) {
            queue.append(Job(id: c.id, novelId: c.novelId, title: c.title, novelTitle: novelTitle, number: c.number))
        }
        persist()
        failed.removeAll { job in chapters.contains { $0.id == job.id } }
        start()
    }

    func delete(_ chapters: [ChapterSummary]) {
        for c in chapters { store.deleteChapter(c.id); downloaded.remove(c.id) }
        store.flush()
        revision += 1
    }

    func deleteNovel(_ id: String) {
        queue.removeAll { $0.novelId == id }
        let ids = store.downloadIndex().values.filter { $0.novelId == id }.map(\.chapterId)
        store.deleteDownloads(novel: id)
        downloaded.subtract(ids)
        store.flush()
        persist()
        revision += 1
    }

    func deleteAll() {
        cancelAll()
        store.deleteAllDownloads()
        store.flush()
        downloaded = []
        revision += 1
    }

    /// After the store was wiped (server change): forget what was downloaded.
    func reset() {
        cancelAll()
        downloaded = []
        failed = []
        revision += 1
    }

    func cancelAll() {
        queue.removeAll()
        worker?.cancel()
        persist()
    }

    func cancel(novel id: String) {
        queue.removeAll { $0.novelId == id }
        persist()
    }

    func dismissFailed(_ job: Job) { failed.removeAll { $0.id == job.id } }

    /// The queue survives relaunch so a background refresh can keep going.
    private func persist() { store.write(queue, key: "download-queue") }

    func restore() {
        guard queue.isEmpty, let saved = store.read([Job].self, key: "download-queue"), !saved.isEmpty else { return }
        queue = saved.filter { !store.hasChapter($0.id) }
    }

    func resume() { restore(); start() }

    /// A bounded slice for a background task: at most `limit` chapters, then stop.
    func drain(limit: Int) async -> Int {
        restore()
        guard worker == nil, let api else { return 0 }
        var done = 0
        while done < limit, !queue.isEmpty, !Task.isCancelled {
            let job = queue.removeFirst()
            if let chapter = try? await api.chapter(job.id, record: false) {
                save(chapter, job)
                done += 1
            } else {
                queue.append(job)
                break
            }
        }
        persist()
        return done
    }

    private func save(_ chapter: ChapterDetail, _ job: Job) {
        store.saveChapter(chapter)
        downloaded.insert(chapter.id)
        store.recordDownload(.init(chapterId: job.id, novelId: job.novelId, novelTitle: job.novelTitle,
                                   chapterTitle: chapter.title, number: chapter.number))
        store.flush()
        revision += 1
    }

    func retryFailed() {
        let jobs = failed
        failed = []
        queue.append(contentsOf: jobs)
        start()
    }

    private func start() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.run()
            self?.worker = nil
            self?.active = nil
        }
    }

    private func run() async {
        while !queue.isEmpty, !Task.isCancelled {
            let job = queue.removeFirst()
            active = job
            do {
                guard let api else { return }
                let chapter = try await api.chapter(job.id, record: false)
                save(chapter, job)
                persist()
            } catch is CancellationError {
                return
            } catch {
                failed.append(job)
            }
        }
    }
}
