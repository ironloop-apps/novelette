import UIKit

/// "Keep screen awake", for as long as someone is reading. A page left open for ten minutes without
/// a turn has usually been put down, or fallen asleep over: the screen may then go off as usual,
/// and stays on again from the next turn.
@MainActor
enum ScreenAwake {
    private static let patience: TimeInterval = 600
    private static var timer: Timer?

    /// A page was opened or turned.
    static func touched(on: Bool) {
        timer?.invalidate()
        timer = nil
        if UIApplication.shared.isIdleTimerDisabled != on { UIApplication.shared.isIdleTimerDisabled = on }
        guard on else { return }
        timer = Timer.scheduledTimer(withTimeInterval: patience, repeats: false) { _ in
            Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    static func release() { touched(on: false) }
}
