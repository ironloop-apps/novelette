import Foundation
import Network

/// Tells when the device has a connection again after being without one.
@MainActor
final class ConnectionWatch {
    private let monitor = NWPathMonitor()
    private var connected: Bool?

    init(back: @escaping @MainActor () -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let now = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                // The first report is how things are now; only a change to connected is news.
                let news = now && self.connected == false
                self.connected = now
                if news { back() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "connection-watch"))
    }

    deinit { monitor.cancel() }
}
