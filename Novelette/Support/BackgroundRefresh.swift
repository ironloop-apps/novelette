import Foundation
import BackgroundTasks
import Network
import Observation

/// Periodic background refresh. When iOS grants a window it re-fetches the Library
/// snapshot (so the app opens on fresh unread counts, offline too) and, if enabled and
/// on Wi-Fi, downloads a few queued chapters. iOS treats the interval as a floor and
/// schedules opportunistically.
///
/// Self-contained on purpose: iOS may launch the app straight into the background,
/// before any SwiftUI scene exists, so this builds its own client and store.
@MainActor
enum BackgroundRefresh {
    static let identifier = "app.ironloop.Novelette.refresh"
    static let intervals = [15, 30, 60, 360, 720]

    struct Preferences: Codable, Equatable {
        var enabled = true
        var intervalMinutes = 60
        var backgroundDownloads = false
    }

    static var preferences: Preferences {
        get {
            guard let data = UserDefaults.standard.data(forKey: "background.prefs"),
                  let prefs = try? JSONDecoder().decode(Preferences.self, from: data) else { return Preferences() }
            return prefs
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "background.prefs")
            schedule()
        }
    }

    static var lastRun: Date? {
        get { UserDefaults.standard.object(forKey: "background.lastRun") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "background.lastRun") }
    }

    private static let monitor: NWPathMonitor = {
        let m = NWPathMonitor()
        m.start(queue: DispatchQueue(label: "path-monitor"))
        return m
    }()

    static var onWiFi: Bool { monitor.currentPath.status == .satisfied && monitor.currentPath.usesInterfaceType(.wifi) }

    /// Called once from `didFinishLaunching`, as BGTaskScheduler requires.
    static func register() {
        _ = monitor
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            Task { @MainActor in handle(task) }
        }
        schedule()
    }

    static func isScheduled() async -> Bool {
        await BGTaskScheduler.shared.pendingTaskRequests().contains { $0.identifier == identifier }
    }

    static func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        let prefs = preferences
        guard prefs.enabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: TimeInterval(prefs.intervalMinutes * 60))
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        schedule()
        let work = Task { @MainActor in await run() }
        let ending = Ending(task)
        // Time is up: the work is stopped and the task completed here, not when the work gets round to it.
        task.expirationHandler = {
            work.cancel()
            DispatchQueue.main.async { MainActor.assumeIsolated { ending.complete(success: false) } }
        }
        Task { @MainActor in ending.complete(success: await work.value) }
    }

    /// Completes a task once, whichever of the work and the system's expiry gets there first.
    @MainActor private final class Ending {
        private let task: BGAppRefreshTask
        private var done = false
        init(_ task: BGAppRefreshTask) { self.task = task }
        func complete(success: Bool) {
            guard !done else { return }
            done = true
            task.setTaskCompleted(success: success)
        }
    }

    /// One pass. Only a fully successful library fetch stamps the last-run time.
    @discardableResult
    static func run(store: OfflineStore = .main) async -> Bool {
        let creds = Credentials(baseURL: Keychain.get("baseURL") ?? "", apiKey: Keychain.get("apiKey") ?? "")
        guard creds.isComplete else { return false }
        let api = APIClient(transport: URLSessionTransport(), credentials: creds)
        // First, so that the unread counts fetched next know of them.
        await ReadOutbox.shared(for: store).drain(using: api)
        do {
            async let lib = api.library()
            async let cats = api.categories()
            async let prog = api.readingProgress()
            // What couldn't be fetched this time stays as it was kept, not written as empty.
            let kept = store.read(AppModel.LibrarySnapshot.self, key: "library")
            let snapshot = AppModel.LibrarySnapshot(library: try await lib, categories: (try? await cats) ?? kept?.categories ?? [],
                                                    progress: (try? await prog) ?? kept?.progress ?? [])
            guard !Task.isCancelled else { return false }
            store.write(snapshot, key: "library")
            if preferences.backgroundDownloads, onWiFi {
                let queue = DownloadQueue.shared(for: store)
                if queue.api == nil { queue.api = api }
                // As many as fit in the time iOS gives: it is stopped when that is up.
                _ = await queue.drain(limit: 20)
            }
            store.flush()
            lastRun = Date()
            DiagnosticLog.shared.record("Background refresh: \(snapshot.library.count) novels")
            return true
        } catch {
            DiagnosticLog.shared.record("Background refresh failed: \(error.localizedDescription)", level: "warn")
            return false
        }
    }
}
