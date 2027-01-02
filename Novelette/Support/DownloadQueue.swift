import Foundation
import Network
import Observation
import UIKit

/// Downloads chapters one after another. Each is fetched without recording a read (`record` is a
/// server concept for the reader only) and written to the offline store. Without a connection the
/// queue waits for one; it outlives the app, and so does what failed.
@MainActor
@Observable
final class DownloadQueue {
    struct Job: Identifiable, Equatable, Codable {
        let id: String; let novelId: String; let title: String
        var novelTitle: String = ""; var number: Double = 0
        /// How many times it has failed so far.
        var tried: Int?
    }

    private let store: OfflineStore
    @ObservationIgnored var api: APIClient?
    private(set) var queue: [Job] = [] { didSet { queuedIDs = Set(queue.map(\.id)) } }
    @ObservationIgnored private var queuedIDs = Set<String>()
    /// Downloaded chapter ids held in memory: checking the disk per chapter made long
    /// chapter lists slow to filter and scroll.
    private(set) var downloaded = Set<String>()
    private(set) var active: Job?
    private(set) var failed: [Job] = [] { didSet { failedIDs = Set(failed.map(\.id)) } }
    private(set) var failedIDs = Set<String>()
    /// The server can't be reached: the rest go on when it can.
    private(set) var waiting = false
    /// A chapter couldn't be written: nothing goes on until the device has room, tried again at the next
    /// start of the app, return to it, or Retry.
    private(set) var storageFull = false
    /// Bumped after every completed chapter so views showing download badges refresh.
    private(set) var revision = 0
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(store: OfflineStore) {
        self.store = store
        downloaded = store.downloadedChapterIDs()
    }

    private static var shared: [String: DownloadQueue] = [:]
    /// The one queue for a store's folder: a background refresh works on the app's own, if it runs.
    static func shared(for store: OfflineStore) -> DownloadQueue {
        if let made = shared[store.root.path] { return made }
        let made = DownloadQueue(store: store)
        shared[store.root.path] = made
        return made
    }

    private var count = DownloadCount()
    /// Which one of how many it is at; nil with nothing on its way.
    var place: (at: Int, of: Int)? { count.place(pending: pendingCount) }

    var pendingCount: Int { queue.count + (active == nil ? 0 : 1) }

    func isDownloaded(_ id: String) -> Bool { downloaded.contains(id) }
    func isQueued(_ id: String) -> Bool { active?.id == id || queuedIDs.contains(id) }

    /// How many were added: those already here or on their way aren't.
    @discardableResult
    func enqueue(_ chapters: [ChapterSummary], novelTitle: String = "") -> Int {
        let new = chapters.filter { !downloaded.contains($0.id) && !isQueued($0.id) }
        guard !new.isEmpty else { return 0 }
        let ids = Set(new.map(\.id))
        failed.removeAll { ids.contains($0.id) }
        count.added(new.count, pending: pendingCount)
        queue += new.map { Job(id: $0.id, novelId: $0.novelId, title: $0.title, novelTitle: novelTitle, number: $0.number) }
        persist()
        resume()
        return new.count
    }

    func delete(_ chapters: [ChapterSummary]) {
        for c in chapters { store.deleteChapter(c.id); downloaded.remove(c.id) }
        for novel in Set(chapters.map(\.novelId)) { store.prunePictures(novel: novel) }
        store.flush()
        revision += 1
    }

    func chaptersMoved(removed: Set<String>, added: Set<String>) {
        guard !removed.isEmpty || !added.isEmpty else { return }
        downloaded.subtract(removed)
        downloaded.formUnion(added)
        revision += 1
    }

    func deleteNovel(_ id: String) {
        cancel(novel: id)
        let ids = store.downloadIndex().values.filter { $0.novelId == id }.map(\.chapterId)
        store.deleteDownloads(novel: id)
        downloaded.subtract(ids)
        store.flush()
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
        failed = []
        cancelAll()
        pictureless = []
        forgetPictureTries()
        downloaded = []
        revision += 1
    }

    func cancelAll() {
        queue.removeAll()
        // Its answer, if it still comes, is not kept (see `fetchNext`).
        active = nil
        waiting = false
        worker?.cancel()
        persist()
    }

    /// How many were still to come.
    @discardableResult
    func cancel(novel id: String) -> Int {
        let gone = queue.filter { $0.novelId == id }.count + (active?.novelId == id ? 1 : 0)
        count.removed(gone)
        queue.removeAll { $0.novelId == id }
        failed.removeAll { $0.novelId == id }
        if active?.novelId == id { active = nil }
        persist()
        return gone
    }

    func dismissFailed(_ job: Job) { failed.removeAll { $0.id == job.id }; persist() }

    /// Queue and failures outlive the app, the chapter being fetched as the queue's first.
    private func persist() {
        store.write((active.map { [$0] } ?? []) + queue, key: "download-queue")
        store.write(failed, key: "download-failed")
    }

    /// After each chapter of a long queue. A copy a moment old does no harm: what it still lists
    /// and is already here is left out when it is read.
    private func persistSoon() {
        guard !persisting else { return }
        persisting = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.persisting = false
            self?.persist()
        }
    }
    @ObservationIgnored private var persisting = false

    private func restore() {
        // Before anything is added to it: a background slice never goes through `resume`.
        if pictureless.isEmpty { pictureless = store.read([String].self, key: "download-pictures") ?? [] }
        guard queue.isEmpty, active == nil, worker == nil else { return }
        if failed.isEmpty { failed = (store.read([Job].self, key: "download-failed") ?? []).filter { !downloaded.contains($0.id) } }
        guard let saved = store.read([Job].self, key: "download-queue"), !saved.isEmpty else { return }
        queue = saved.filter { !downloaded.contains($0.id) }
    }

    /// At launch, on every return to the app, and when the connection is back.
    func resume() {
        restore()
        outOfTime = false
        waiting = false
        storageFull = false
        start()
        fetchPictures()
        // Pictures that came while the chapter was read, or the app was stopped in between.
        for id in store.awaitedCopies().keys where downloaded.contains(id) { replaceOld(with: id) }
    }

    /// The copy from the source a novel was moved away from goes once this one is whole.
    private func replaceOld(with id: String) {
        guard let old = store.replaceCopy(arrived: id) else { return }
        downloaded.remove(old.chapterId)
        revision += 1
        // Looks through all that is left of the novel, so only after the last one.
        let index = store.downloadIndex()
        if !store.awaitedCopies().values.contains(where: { index[$0]?.novelId == old.novelId }) { store.prunePictures(novel: old.novelId) }
    }

    /// Fetches chapters from the source a novel was moved to. `pairs`: which downloaded one each of
    /// them takes the place of, once it has arrived.
    func replace(_ pairs: [String: String], with chapters: [ChapterSummary], novelTitle: String) -> Int {
        store.awaitCopies(pairs)
        let queued = enqueue(chapters.filter { pairs[$0.id] != nil }, novelTitle: novelTitle)
        // Those that were here already.
        if queued == 0 { resume() }
        return queued
    }

    /// A bounded slice for a background task: at most `limit` chapters, then stop.
    func drain(limit: Int) async -> Int {
        restore()
        guard worker == nil, active == nil, !draining else { return 0 }
        draining = true
        // Those of earlier chapters too.
        fetchPictures()
        var done = 0
        while done < limit, !queue.isEmpty, !Task.isCancelled {
            guard await fetchNext() == .saved else { break }
            done += 1
        }
        // Their pictures belong to the slice, and stop with it.
        let pictures = picturing
        await withTaskCancellationHandler { await pictures?.value } onCancel: { pictures?.cancel() }
        persist()
        draining = false
        // The app was opened meanwhile, or something added: on with the rest.
        if startAfterDraining {
            startAfterDraining = false
            // Not as the system takes the time back, unless the app is on screen by now.
            if !Task.isCancelled || UIApplication.shared.applicationState == .active { start() }
        }
        return done
    }
    /// A background slice is at work. Only one of the two may be, or both would take chapters
    /// from the queue and each lose track of the other's.
    @ObservationIgnored private var draining = false
    @ObservationIgnored private var startAfterDraining = false

    /// It is on the disk now: only then it counts as downloaded.
    private func keep(_ chapter: ChapterDetail, _ job: Job) {
        downloaded.insert(chapter.id)
        store.recordDownload(.init(chapterId: job.id, novelId: job.novelId, novelTitle: job.novelTitle,
                                   chapterTitle: chapter.title, number: chapter.number))
        revision += 1
        guard !ChapterPictures.sources(of: chapter).isEmpty else { return replaceOld(with: chapter.id) }
        pictureless.append(chapter.id)
        store.write(pictureless, key: "download-pictures")
        fetchPictures()
    }

    // MARK: Their pictures

    /// Downloaded chapters whose pictures are still to come.
    @ObservationIgnored private var pictureless: [String] = []
    @ObservationIgnored private var picturing: Task<Void, Never>?

    /// How often each picture has failed, given up at `DownloadRetry.tries`; until all are through.
    @ObservationIgnored private var pictureTries: [String: Int] = [:]
    /// Chapters with a picture that is asked for again in a while: the others go first.
    @ObservationIgnored private var resting = Set<String>()
    @ObservationIgnored private var rests = 0
    @ObservationIgnored var restFor: (Int) -> TimeInterval = DownloadRetry.pause(waits:)

    private func forgetPictureTries() { pictureTries = [:]; resting = []; rests = 0 }

    private func rest(_ id: String) {
        resting.insert(id)
        guard resting.count == 1 else { return }
        let pause = restFor(rests)
        rests += 1
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            self?.resting = []
            self?.fetchPictures()
        }
    }

    /// Beside the chapters, one picture at a time. Without a connection the rest wait for the next
    /// start or download; one that can't be had is left to when the chapter is read.
    private func fetchPictures() {
        guard picturing == nil, !pictureless.isEmpty, let api else { return }
        picturing = Task { [weak self] in
            await self?.workPictures(api)
            self?.picturing = nil
        }
    }

    private func workPictures(_ api: APIClient) async {
        while let id = pictureless.first(where: { !resting.contains($0) }), !Task.isCancelled {
            var again = false
            if let chapter = store.chapter(id) {
                for src in ChapterPictures.sources(of: chapter) where !store.hasPicture(src, novel: chapter.novelId) {
                    let file = ChapterPictures.file(src), tried = pictureTries[file] ?? 0
                    guard tried < DownloadRetry.tries, let request = api.coverRequest(for: src) else { continue }
                    do {
                        let data = try await api.imageData(request)
                        // Deleted while it was on its way.
                        guard downloaded.contains(id) else { break }
                        store.savePicture(data, src: src, novel: chapter.novelId)
                    } catch {
                        if Task.isCancelled || error is CancellationError { return }
                        let there = DownloadRetry.isUnclear(error) ? await api.isThere() : true
                        if Task.isCancelled { return }
                        switch DownloadRetry.picture(error, tried: tried + 1, serverThere: there) {
                        case .wait: return
                        case .later: pictureTries[file] = tried + 1; again = true
                        case .giveUp: pictureTries[file] = DownloadRetry.tries
                        }
                    }
                }
            }
            if again, downloaded.contains(id) { rest(id); continue }
            replaceOld(with: id)
            pictureless.removeAll { $0 == id }
            if pictureless.isEmpty { forgetPictureTries() }
            store.write(pictureless, key: "download-pictures")
        }
    }

    func retryFailed() {
        count.added(failed.count, pending: pendingCount)
        queue += failed.map { var job = $0; job.tried = nil; return job }
        failed = []
        persist()
        resume()
    }

    // MARK: Working through it

    private func start() {
        if draining { startAfterDraining = true; return }
        guard worker == nil, !queue.isEmpty, !outOfTime, !waiting, !storageFull else { return }
        keepTime()
        worker = Task { [weak self] in
            await self?.run()
            guard let self else { return }
            self.worker = nil
            self.persist()
            self.leaveTime()
            // Something was added after everything was cancelled, before this had stopped.
            self.start()
        }
    }

    private func run() async {
        while !queue.isEmpty, !Task.isCancelled {
            switch await fetchNext() {
            case .saved: waits = 0
            case .failed, .dropped: break
            case .later: try? await Task.sleep(nanoseconds: 3_000_000_000)
            case .wait: return waitForServer()
            case .full: return
            }
        }
    }

    private enum Outcome { case saved, failed, dropped, later, wait, full }

    private func fetchNext() async -> Outcome {
        guard let api, !queue.isEmpty else { return .wait }
        var job = queue.removeFirst()
        active = job
        do {
            let chapter = try await api.chapter(job.id, prefetch: 0, record: false, patient: true)
            // Cancelled, or its novel's downloads deleted, while it was on its way.
            guard active?.id == job.id else { return .dropped }
            // It stays the active one while it is written, so cancelling or removing it meanwhile counts.
            let written = await store.trySaveChapter(chapter)
            guard active?.id == job.id else {
                // Cancelled or removed while it was being written: it stays removed.
                if written { store.deleteChapter(chapter.id) }
                return .dropped
            }
            active = nil
            guard written else {
                // The job stays first in line, and the queue stops until there is room.
                queue.insert(job, at: 0)
                storageFull = true
                persist()
                return .full
            }
            keep(chapter, job)
            persistSoon()
            return .saved
        } catch {
            let there = DownloadRetry.isUnclear(error) ? await api.isThere() : true
            guard active?.id == job.id else { return .dropped }
            active = nil
            defer { persist() }
            // Stopped by the system, not by the reader: first in line when the app is back.
            if error is CancellationError { queue.insert(job, at: 0); return .wait }
            let tried = (job.tried ?? 0) + 1
            switch DownloadRetry.after(error, tried: tried, serverThere: there) {
            case .wait:
                queue.insert(job, at: 0)
                return .wait
            case .later:
                job.tried = tried
                queue.insert(job, at: min(DownloadRetry.letPass, queue.count))
                return .later
            case .giveUp:
                job.tried = tried
                failed.append(job)
                return .failed
            }
        }
    }

    // MARK: Waiting for the server

    @ObservationIgnored private var waits = 0
    @ObservationIgnored private var monitor: NWPathMonitor?

    /// Goes on as soon as the device has a connection again; a server that is down behind a good
    /// one is asked now and then.
    private func waitForServer() {
        guard !queue.isEmpty else { return }
        waiting = true
        let pause = DownloadRetry.pause(waits: waits)
        waits += 1
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            self?.serverMayBeBack()
        }
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor in self?.connection(connected) }
        }
        monitor.start(queue: DispatchQueue(label: "download-path"))
        self.monitor = monitor
    }

    @ObservationIgnored private var connected: Bool?
    private func connection(_ now: Bool) {
        // The first report is how things are now; only a change to connected is news.
        if now, connected == false { serverMayBeBack() }
        connected = now
    }

    private func serverMayBeBack() {
        guard waiting else { return }
        waiting = false
        start()
    }

    // MARK: Time in the background

    @ObservationIgnored private var time = UIBackgroundTaskIdentifier.invalid
    /// The system's time ran out: nothing starts until the app is back.
    @ObservationIgnored private var outOfTime = false

    /// Leaving the app gives the queue the half minute or so that iOS allows.
    private func keepTime() {
        guard time == .invalid else { return }
        time = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in
            MainActor.assumeIsolated {
                self?.outOfTime = true
                self?.worker?.cancel()
                self?.leaveTime()
            }
        }
    }

    private func leaveTime() {
        guard time != .invalid else { return }
        UIApplication.shared.endBackgroundTask(time)
        time = .invalid
    }
}
