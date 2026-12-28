import SwiftUI
import UIKit

extension View {
    /// For a page that grew out of its cover: a drag down from its top always belongs to closing it.
    ///
    /// The system closes such a page by itself, but its gesture and the page's own scrolling race for the
    /// finger, and a quick drag was sometimes the scrolling's: it pulled to refresh, or did nothing at all.
    func closesUnderTheFinger() -> some View { background { ClosingDragProbe().allowsHitTesting(false).accessibilityHidden(true) } }
}

/// Finds the page it is in, and gives it the gesture.
private struct ClosingDragProbe: UIViewRepresentable {
    func makeCoordinator() -> ClosingDrag { ClosingDrag() }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.drag = context.coordinator
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {}

    static func dismantleUIView(_ view: Probe, coordinator: ClosingDrag) { coordinator.leave() }

    final class Probe: UIView {
        weak var drag: ClosingDrag?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var next: UIResponder? = self
            while let responder = next {
                if let page = responder as? UIViewController, page.parent is UINavigationController { drag?.join(page); return }
                next = responder.next
            }
        }
    }
}

/// Keeps the scrolling off a drag that closes, and leaves the closing to the system's own gesture. Where that
/// one let the drag go by, the page is closed when the finger lifts.
@MainActor
final class ClosingDrag: NSObject, UIGestureRecognizerDelegate {
    /// The name of a drag that has a job of its own down a page (ticking chapters): it is asked before this one.
    nonisolated static let goesFirst = "goes before closing"

    private weak var page: UIViewController?
    private lazy var pan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(moved))
        pan.name = "closing"
        pan.maximumNumberOfTouches = 1
        // Once it is a closing drag the touch is its own: the row under the finger isn't tapped.
        pan.cancelsTouchesInView = true
        // A wheel or two fingers on a trackpad scroll.
        pan.allowedScrollTypesMask = []
        pan.delegate = self
        return pan
    }()
    /// What scrolls under the finger, from the inside out.
    private var lists: [UIScrollView] = []

    func join(_ page: UIViewController) {
        guard #available(iOS 18.0, *), self.page !== page else { return }
        leave()
        self.page = page
        page.view.addGestureRecognizer(pan)
    }

    func leave() {
        page?.view.removeGestureRecognizer(pan)
        page = nil
    }

    /// The page on top of others, with nothing moving yet.
    private var stands: UINavigationController? {
        guard let page, let navigation = page.navigationController, navigation.topViewController === page,
              navigation.viewControllers.count > 1, navigation.transitionCoordinator == nil,
              page.presentedViewController == nil else { return nil }
        return navigation
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        lists = []
        var view = touch.view
        while let here = view, here !== page?.view {
            if let list = here as? UIScrollView { lists.append(list) }
            view = here.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard stands != nil, let view = page?.view else { return false }
        let atTop = lists.allSatisfy { ClosingPull.atTop(offset: $0.contentOffset.y, inset: $0.adjustedContentInset.top) }
        return ClosingPull.begins(velocity: pan.velocity(in: view), atTop: atTop)
    }

    /// The scrolling waits until this is no closing drag, which is known as soon as the finger moves.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        lists.contains { $0.panGestureRecognizer === other }
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        other.name == Self.goesFirst
    }

    /// Everything else goes on beside it, above all the system's gesture that closes.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !lists.contains { $0.panGestureRecognizer === other }
    }

    @objc private func moved() {
        guard pan.state == .ended, let view = page?.view.window else { return }
        let moved = pan.translation(in: view).y, velocity = pan.velocity(in: view).y
        guard ClosingPull.closes(moved: moved, velocity: velocity, height: view.bounds.height) else { return }
        // The system's own gesture ends with the same touch: only where it isn't closing the page already.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            self?.close(flicked: ClosingPull.flicked(velocity))
        }
    }

    private func close(flicked: Bool) {
        // It followed the finger and let the page go back: only a flick closes it all the same, once it is back.
        if let turn = page?.navigationController?.transitionCoordinator, turn.isCancelled {
            guard flicked else { return }
            turn.animate(alongsideTransition: nil) { [weak self] _ in
                Task { @MainActor in self?.stands?.popViewController(animated: true) }
            }
        } else {
            stands?.popViewController(animated: true)
        }
    }
}
