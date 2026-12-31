import UIKit

/// A tap that knows how long the finger was down (see PageTap.press). By the touches' own times: a busy
/// app hears of them late.
final class PageTapRecognizer: UITapGestureRecognizer {
    private(set) var heldFor: TimeInterval = 0
    private var began: TimeInterval?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if began == nil { began = touches.map(\.timestamp).min(); heldFor = 0 }
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let began, let ended = touches.map(\.timestamp).max() { heldFor = ended - began }
        super.touchesEnded(touches, with: event)
    }

    override func reset() {
        super.reset()
        began = nil
    }
}
