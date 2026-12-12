import SwiftUI
import UIKit

/// Pull-down-to-close for a full-screen cover, driven from UIKit gestures.
/// The whole presented screen follows the finger and, on release, either springs back
/// or carries on down and off. The cover is then removed with no animation of its own,
/// so closing is one continuous motion instead of a slide followed by a second slide.
@MainActor
enum PullToClose {
    /// The root view of the presented screen that `view` is in.
    static func screen(of view: UIView) -> UIView? {
        var responder: UIResponder? = view
        while let r = responder, !(r is UIViewController) { responder = r.next }
        guard var controller = responder as? UIViewController else { return nil }
        while let parent = controller.parent { controller = parent }
        return controller.view
    }

    static func track(_ view: UIView, by dy: CGFloat) {
        guard let screen = screen(of: view) else { return }
        screen.transform = CGAffineTransform(translationX: 0, y: max(0, dy))
        // For the tours: proof that the visible screen followed the finger.
        let probe = PerfProbe.shared
        if probe.enabled {
            if (probe.results["pull.moves"] ?? 0) == 0 { probe.begin("pull") }
            probe.record("pull.moves", (probe.results["pull.moves"] ?? 0) + 1)
            probe.record("pull.max", max(probe.results["pull.max"] ?? 0, Double(dy)))
            probe.record("pull.onscreen", screen.window == nil ? 0 : 1)
        }
    }

    static func offset(of view: UIView) -> CGFloat { screen(of: view)?.transform.ty ?? 0 }

    /// Releases the pull: closes when pulled far or flicked, otherwise springs back.
    /// `closed` runs once the screen is fully off.
    static func release(_ view: UIView, velocity: CGFloat, closed: @escaping () -> Void) {
        guard let screen = screen(of: view) else { return }
        let current = screen.transform.ty
        let close = current > 120 || (velocity > 700 && current > 10)
        let target = close ? screen.bounds.height : 0
        let distance = max(abs(target - current), 1)
        // UIKit's spring takes velocity as a fraction of the distance per second.
        let springVelocity = min(max(velocity / distance, 0), 12)
        UIView.animate(withDuration: close ? 0.28 : 0.4, delay: 0,
                       usingSpringWithDamping: close ? 1 : 0.86, initialSpringVelocity: springVelocity,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            screen.transform = CGAffineTransform(translationX: 0, y: target)
        } completion: { _ in
            if close {
                closed()
                PerfProbe.shared.end("pull")
            }
        }
    }
}

extension View {
    /// Lets what's underneath show while a pull-to-close cover slides away.
    func pullToCloseBackground() -> some View { presentationBackground(.clear) }
}

/// Removes a cover that has already slid off screen, without the standard slide-down.
@MainActor
func removeCoverWithoutAnimation(_ body: () -> Void) {
    var t = Transaction()
    t.disablesAnimations = true
    withTransaction(t, body)
}
