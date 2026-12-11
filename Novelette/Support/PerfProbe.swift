import Foundation
import SwiftUI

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

    func record(_ name: String, _ seconds: Double) {
        guard enabled else { return }
        results[name] = seconds
        onChange?()
    }

    func resetStall() { maxStall = 0 }

    /// "name=0.123s; …; stall=0.456s" for the probe element.
    var summary: String {
        (results.sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.3f", $0.value))s" }
         + ["stall=\(String(format: "%.3f", maxStall))s"]).joined(separator: "; ")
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
struct PerfProbeView: View {
    @State private var text = ""
    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("perf.probe")
                .accessibilityLabel(text)
            // Tapped by tests before a timed action, so the stall reading belongs to that action.
            Button { PerfProbe.shared.resetStall(); text = PerfProbe.shared.summary } label: { Color.clear.frame(width: 2, height: 2) }
                .accessibilityIdentifier("perf.reset")
        }
        // Below the status bar, where taps reach the app.
        .padding(.top, 64)
        .onAppear {
            PerfProbe.shared.startWatchdog()
            PerfProbe.shared.onChange = { text = PerfProbe.shared.summary }
        }
    }
}
