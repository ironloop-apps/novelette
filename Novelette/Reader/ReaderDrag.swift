import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Sees every finger on an open reader, whatever the page's recognisers make of it, and stops none of them.
/// It tells the system's drag what the finger came down on (see ReaderSwipeClose), and where that drag, for
/// all it was allowed, doesn't take the page, moves the page itself and closes the reader. One of the two
/// has a drag, never both: the system isn't let in any more once the page follows from here.
final class ReaderDrag: UIGestureRecognizer {
    private weak var reader: ReaderHostingController?
    private var finger: UITouch?
    private var start = CGPoint.zero
    private var drag: CloseDrag?
    /// The reader's `departures` as the finger came down: one more, and the system has it.
    private var departures = 0
    /// Where the finger was when the page began to follow it.
    private var pulledFrom = CGPoint.zero
    /// The text that would give under the same finger.
    private weak var text: UIScrollView?

    init(reader: ReaderHostingController) {
        self.reader = reader
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func reset() {
        super.reset()
        finger = nil
        drag = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, let touch = touches.first else { return leave() }
        finger = touch
        start = touch.location(in: nil)
        ReaderSwipeClose.pointer = touch.type == .indirectPointer
        ReaderSwipeClose.under = under(touch.view)
        departures = reader?.departures ?? 0
        drag = touches.count == 1 && reader?.isBare == true ? CloseDrag(at: touch.timestamp) : nil
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger), var drag, let reader else { return }
        let now = CACurrentMediaTime(), counted = drag.counts
        // Each with its own time: a busy app is told of many at once.
        for touch in event.coalescedTouches(for: finger) ?? [finger] {
            let at = touch.location(in: nil)
            drag.moved(dx: at.x - start.x, dy: at.y - start.y, at: touch.timestamp, now: now) { dx, dy in
                ReaderSwipeClose.begins(willBegin: false, at: start, velocity: CGVector(dx: dx, dy: dy), barBottom: reader.barBottom)
            }
        }
        if drag.counts, !counted {
            // For the tours: who closed it, of this drag alone.
            for name in ["close.bySystem", "close.followed", "close.byPage"] { PerfProbe.shared.record(name, 0) }
        }
        if drag.counts, reader.departures != departures {
            PerfProbe.shared.record("close.bySystem", 1)
            drag.taken()
            reader.letGo()
        }
        let at = finger.location(in: nil)
        // One still on its way back may be the system's yet, which catches it.
        if reader.isAtRest, drag.follow(now: now) {
            PerfProbe.shared.record("close.followed", 1)
            pulledFrom = at
            if let pan = text?.panGestureRecognizer, pan.isEnabled { pan.isEnabled = false; pan.isEnabled = true }
        }
        if drag.follows { reader.pull(by: CGVector(dx: at.x - pulledFrom.x, dy: at.y - pulledFrom.y), from: pulledFrom) }
        self.drag = drag
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        if let drag, let reader {
            let closes = drag.closes(at: finger.timestamp) && ReaderSwipeClose.owner() != .words
            if drag.follows {
                PerfProbe.shared.record("close.byPage", closes ? 1 : 0)
                reader.letGo()
                if closes { reader.close?() }
            } else if closes {
                Self.close(reader, unlessLeft: departures)
            }
        }
        state = .failed
    }

    /// Let go of before the page followed: quicker than the system could begin, which may be about to, or
    /// while the reader still came up or sprang back. That is waited for, a second at the most.
    private static func close(_ reader: ReaderHostingController, unlessLeft departures: Int, tries: Int = 20) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak reader] in
            MainActor.assumeIsolated {
                guard let reader, reader.isBare else { return }
                guard reader.departures == departures else { return PerfProbe.shared.record("close.bySystem", 1) }
                guard reader.isAtRest else {
                    if tries > 0 { close(reader, unlessLeft: departures, tries: tries - 1) }
                    return
                }
                PerfProbe.shared.record("close.byPage", 1)
                reader.close?()
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        leave()
        state = .failed
    }

    /// The page goes back to its place, and this finger moves it no more.
    private func leave() {
        if drag?.follows == true { reader?.letGo() }
        drag?.taken()
    }

    /// What lies over a page in the reader isn't in it.
    private func under(_ touched: UIView?) -> PageClose.Under {
        text = nil
        var next = touched, scrolled = false
        while let now = next, now !== view {
            if let scroll = now as? UIScrollView, scroll.isScrollEnabled {
                text = scroll
                if scroll.contentOffset.y > 1 - scroll.adjustedContentInset.top { scrolled = true }
            }
            // The page of a book has its scroll view inside it, that of a chapter is one.
            if ReaderSwipeClose.pages.contains(now) { return scrolled ? .scrolledText : .page }
            next = now.superview
        }
        return .other
    }
}

/// Stands before the drag of UIKit's page curl, which asks no direction that can be relied on: a finger that
/// goes down curls nothing and closes the reader. The curl's drag fails by itself then, as every other way
/// of turning pages does; made to wait for another recogniser instead, it kept the system's drag from
/// beginning. All else is UIKit's own delegate's to answer.
final class CurlGate: NSObject, UIGestureRecognizerDelegate {
    private nonisolated(unsafe) weak var own: UIGestureRecognizerDelegate?

    init(before curl: UIPanGestureRecognizer) {
        own = curl.delegate
        super.init()
        curl.delegate = self
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if let pan = g as? UIPanGestureRecognizer {
            let speed = pan.velocity(in: pan.view), way = pan.translation(in: pan.view)
            let to = speed == .zero ? way : speed
            if to != .zero, PageClose.isDown(dx: to.x, dy: to.y) { return false }
        }
        return own?.gestureRecognizerShouldBegin?(g) ?? true
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || own?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        own?.responds(to: selector) == true ? own : super.forwardingTarget(for: selector)
    }
}
