import UIKit

/// "Keep screen awake", for as long as someone is reading. A page left open for ten minutes without
/// a turn has usually been put down, or fallen asleep over: the screen may then go off as usual,
/// and stays on again from the next turn.
@MainActor
enum ScreenAwake {
    private static let patience: TimeInterval = 600
    private static var timer: Timer?
    private static var lastTouched = Date.distantPast

    /// A page was opened or turned.
    static func touched(on: Bool) {
        if UIApplication.shared.isIdleTimerDisabled != on { UIApplication.shared.isIdleTimerDisabled = on }
        guard on else {
            timer?.invalidate()
            timer = nil
            return
        }
        // Scrolling comes here every frame: the timer is left alone and looks at this when it goes off.
        lastTouched = Date()
        if timer == nil { wait(patience) }
    }

    private static func wait(_ seconds: TimeInterval) {
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated {
                timer = nil
                // At most `patience`, should the clock have been set back.
                let left = min(patience, patience - Date().timeIntervalSince(lastTouched))
                if left > 1 { wait(left) } else { UIApplication.shared.isIdleTimerDisabled = false }
            }
        }
    }

    static func release() { touched(on: false) }
}
