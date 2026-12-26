import UIKit

/// "Keep screen awake", for as long as a reader is open (a sheet over the page changes nothing),
/// without a time limit. Let go when the reader closes or the app leaves the front.
@MainActor
enum ScreenAwake {
    private static var rule = KeepAwakeRule()
    private static var observers: [NSObjectProtocol] = []

    /// A page was opened or turned, or the switch changed.
    static func touched(on: Bool) {
        watchFront()
        rule.wanted = on
        apply()
    }

    static func release() { touched(on: false) }

    /// The app lock came up or was opened. What the reader wants stays known meanwhile.
    static func locked(_ on: Bool) {
        watchFront()
        rule.locked = on
        apply()
    }

    private static func apply() {
        let hold = rule.holds
        if UIApplication.shared.isIdleTimerDisabled != hold { UIApplication.shared.isIdleTimerDisabled = hold }
    }

    private static func watchFront() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for (name, front) in [(UIApplication.willResignActiveNotification, false), (UIApplication.didBecomeActiveNotification, true)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    rule.inFront = front
                    apply()
                }
            })
        }
    }
}
