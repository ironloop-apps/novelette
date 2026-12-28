import Foundation
import SwiftUI
import UIKit

/// Timings for UI tests: named intervals measured inside the app, plus the longest
/// main-thread stall seen. Test-tool overhead (accessibility queries over a big screen)
/// is excluded, so a slow test says whether the app itself is slow, and where.
/// Only active with `-uiTesting`; a no-op otherwise.
@MainActor
final class PerfProbe {
    static let shared = PerfProbe()
    let enabled = ProcessInfo.processInfo.arguments.contains("-uiTesting")
    private var starts: [String: CFAbsoluteTime] = [:]
    private(set) var results: [String: Double] = [:]
    private var maxStall: Double = 0
    private var watchdog: Thread?
    var onChange: (() -> Void)?

    func begin(_ name: String) {
        guard enabled else { return }
        starts[name] = CFAbsoluteTimeGetCurrent()
        // The worst stall reported is the worst since the latest measured action began.
        maxStall = 0
    }

    func end(_ name: String) {
        guard enabled, let start = starts.removeValue(forKey: name) else { return }
        results[name] = CFAbsoluteTimeGetCurrent() - start
        onChange?()
    }

    func measure<T>(_ name: String, _ work: () -> T) -> T {
        guard enabled else { return work() }
        let start = CFAbsoluteTimeGetCurrent()
        let value = work()
        results[name] = CFAbsoluteTimeGetCurrent() - start
        onChange?()
        return value
    }

    /// How many times each timing was recorded, for telling a one-off from a loop.
    private(set) var counts: [String: Int] = [:]

    func record(_ name: String, _ seconds: Double) {
        counts[name, default: 0] += 1
        guard enabled else { return }
        results[name] = seconds
        onChange?()
    }

    func count(_ name: String) {
        guard enabled else { return }
        counts[name, default: 0] += 1
    }

    private var shown: [String: [String: String]] = [:]

    /// Counts a pass of a view's body, and under "name.value" each value that made it differ from the last.
    func pass(_ name: String, _ values: () -> KeyValuePairs<String, Any>) {
        guard enabled else { return }
        count(name)
        let last = shown[name]
        var now: [String: String] = [:]
        for (key, value) in values() {
            now[key] = String(describing: value)
            if let last, last[key] != now[key] { count("\(name).\(key)") }
        }
        shown[name] = now
    }

    /// What keys and menus came to, the latest last, and who has the keys as this is read.
    private var keys: [String] = []
    func key(_ what: String) {
        guard enabled else { return }
        keys = Array((keys + [what]).suffix(160))
    }

    private var keyState: String {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let came = keys.isEmpty ? "none" : keys.joined(separator: " > ")
        let holder = UIResponder.first.map { String(describing: type(of: $0)) } ?? "nobody"
        let front = window.map { String(describing: type(of: $0)) } ?? "no window"
        return "keys: \(came), held by \(holder) in \(front)"
    }

    func resetStall() { maxStall = 0 }

    /// "name=0.123s; …; stall=0.456s" for the probe element.
    var summary: String {
        (results.sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.3f", $0.value))s" }
         + ["stall=\(String(format: "%.3f", maxStall))s", keyState]).joined(separator: "; ")
    }

    /// A background thread pings the main thread every 20 ms; the longest wait is the worst stall.
    func startWatchdog() {
        guard enabled, watchdog == nil else { return }
        let thread = Thread { [weak self] in
            while true {
                let sent = CFAbsoluteTimeGetCurrent()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    let waited = CFAbsoluteTimeGetCurrent() - sent
                    MainActor.assumeIsolated {
                        if let self, waited > self.maxStall { self.maxStall = waited; self.onChange?() }
                    }
                    done.signal()
                }
                done.wait()
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        thread.start()
        watchdog = thread
    }
}

/// A 1-point element carrying the probe's summary for UI tests to read.
///
/// A plain UIKit view whose label is read when a test asks for it. It used to be SwiftUI
/// state updated on every new stall, and each update re-rendered the screen around it: an
/// open menu was then rebuilt in place (and UIKit searched the whole screen for focus), which
/// made a longer stall, which updated the label again. On a slow CI machine that kept going.
/// One sits on the app's root and one on each reader, which covers the root while it is open.
enum PerfProbeView {
    /// Adds the probe below the status bar, where taps reach the app. Only with `-uiTesting`.
    @MainActor
    static func install(in view: UIView) {
        guard PerfProbe.shared.enabled else { return }
        PerfProbe.shared.startWatchdog()
        let probe = ProbeView()
        probe.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(probe)
        NSLayoutConstraint.activate([
            probe.widthAnchor.constraint(equalToConstant: 1),
            probe.heightAnchor.constraint(equalToConstant: 1),
            probe.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            probe.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 64),
        ])
    }

    final class ProbeView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = false
            isAccessibilityElement = true
            accessibilityIdentifier = "perf.probe"
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        override var accessibilityLabel: String? {
            get { PerfProbe.shared.summary }
            set {}
        }
    }
}
