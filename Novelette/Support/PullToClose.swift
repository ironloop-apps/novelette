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

    enum Axis { case vertical, horizontal }

    static func track(_ view: UIView, by dy: CGFloat, axis: Axis = .vertical) {
        guard let screen = screen(of: view) else { return }
        screen.transform = axis == .vertical ? CGAffineTransform(translationX: 0, y: max(0, dy)) : CGAffineTransform(translationX: max(0, dy), y: 0)
        // For the tours: proof that the visible screen followed the finger.
        let probe = PerfProbe.shared
        if probe.enabled {
            if (probe.results["pull.moves"] ?? 0) == 0 { probe.begin("pull"); FrameWatch.shared.start() }
            probe.record("pull.moves", (probe.results["pull.moves"] ?? 0) + 1)
            probe.record("pull.max", max(probe.results["pull.max"] ?? 0, Double(dy)))
            probe.record("pull.onscreen", screen.window == nil ? 0 : 1)
        }
    }

    static func offset(of view: UIView) -> CGFloat { screen(of: view)?.transform.ty ?? 0 }

    /// Releases the pull: closes when pulled far or flicked, otherwise springs back.
    /// `closed` runs once the screen is fully off.
    static func release(_ view: UIView, velocity: CGFloat, axis: Axis = .vertical, closed: @escaping () -> Void) {
        guard let screen = screen(of: view) else { return }
        let vertical = axis == .vertical
        let current = vertical ? screen.transform.ty : screen.transform.tx
        // Sideways, as going back: past a third of the width, or a flick.
        let close = vertical ? (current > 120 || (velocity > 700 && current > 10))
                             : (current > screen.bounds.width / 3 || (velocity > 500 && current > 20))
        let target = close ? (vertical ? screen.bounds.height : screen.bounds.width) : 0
        let distance = max(abs(target - current), 1)
        // UIKit's spring takes velocity as a fraction of the distance per second.
        let springVelocity = min(max(velocity / distance, 0), 12)
        UIView.animate(withDuration: close ? 0.28 : 0.4, delay: 0,
                       usingSpringWithDamping: close ? 1 : 0.86, initialSpringVelocity: springVelocity,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            screen.transform = vertical ? CGAffineTransform(translationX: 0, y: target) : CGAffineTransform(translationX: target, y: 0)
        } completion: { _ in
            if close {
                FrameWatch.shared.stop()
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

/// For the tours: the longest gap between drawn frames while a pull runs, in seconds.
/// Anything much over 1/60 s is a visible hitch.
@MainActor
final class FrameWatch: NSObject {
    static let shared = FrameWatch()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var worst: CFTimeInterval = 0
    private var frames = 0

    func start() {
        guard link == nil else { return }
        last = 0; worst = 0; frames = 0
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if last > 0 { worst = max(worst, link.timestamp - last) }
        last = link.timestamp
        frames += 1
    }

    func stop(as name: String = "pull") {
        link?.invalidate()
        link = nil
        PerfProbe.shared.record(name + ".hitch", worst)
        PerfProbe.shared.record(name + ".frames", Double(frames))
    }

    /// Watches frames for a short while after an action (opening a panel, switching modes).
    func watch(_ name: String, for seconds: Double = 0.8) {
        guard PerfProbe.shared.enabled else { return }
        link?.invalidate()
        link = nil
        start()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.stop(as: name) }
    }
}

/// A pull-down-to-close surface for screens with nothing to scroll yet (loading, an
/// error): the reader closes the same way whether or not its pages have arrived.
struct PullToCloseSurface: UIViewRepresentable {
    let closed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.closed = closed }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var closed: () -> Void = {}

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return v.y > abs(v.x)
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let view = g.view else { return }
            switch g.state {
            case .changed: PullToClose.track(view, by: g.translation(in: view).y)
            case .ended, .cancelled, .failed:
                PullToClose.release(view, velocity: g.state == .ended ? g.velocity(in: view).y : 0) { [weak self] in self?.closed() }
            default: break
            }
        }
    }
}
