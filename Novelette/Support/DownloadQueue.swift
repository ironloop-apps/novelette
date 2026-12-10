import Foundation
import Observation

/// Sequential chapter downloader. Each chapter is fetched without recording a read
/// (`record` is a server concept for the reader only) and written to the offline store.
@MainActor
@Observable
final class DownloadQueue {
    struct Job: Identifiable, Equatable { let id: String; let novelId: String; let title: String }

    private let store: OfflineStore
    @ObservationIgnored var api: APIClient?
    private(set) var queue: [Job] = []
    private(set) var active: Job?
    private(set) var failed: [Job] = []
    /// Bumped after every completed chapter so views showing download badges refresh.
    private(set) var revision = 0
    private var worker: Task<Void, Never>?

    init(store: OfflineStore) { self.store = store }

    var pendingCount: Int { queue.count + (active == nil ? 0 : 1) }

    func isDownloaded(_ id: String) -> Bool { _ = revision; return store.hasChapter(id) }
    func isQueued(_ id: String) -> Bool { active?.id == id || queue.contains { $0.id == id } }

    func enqueue(_ chapters: [ChapterSummary]) {
        for c in chapters where !store.hasChapter(c.id) && !isQueued(c.id) {
            queue.append(Job(id: c.id, novelId: c.novelId, title: c.title))
        }
        failed.removeAll { job in chapters.contains { $0.id == job.id } }
        start()
    }

    func delete(_ chapters: [ChapterSummary]) {
        for c in chapters { store.deleteChapter(c.id) }
        store.flush()
        revision += 1
    }

    func cancelAll() {
        queue.removeAll()
        worker?.cancel()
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
                store.saveChapter(chapter)
                store.flush()
                revision += 1
            } catch is CancellationError {
                return
            } catch {
                failed.append(job)
            }
        }
    }
}
