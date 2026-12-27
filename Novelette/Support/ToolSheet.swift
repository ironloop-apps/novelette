import SwiftUI
import UIKit

// How everything that opens over a page looks and closes. On iPhone nothing changes: half height or
// full, as each asks. On iPad there are two sheets, both real ones in the middle of the window, so
// that all of them close alike: dragged down, by a tap beside them, with their button or with Escape.
//   toolSheet   anything with a list or a text to read: wide enough for its lines, nearly as tall as the window
//   smallSheet  a word, a highlight, a few choices: the system's form
// Popovers are for what hangs from a spot (a name, a margin note, the Aa button), and a drag down
// from their top closes them too (`closesByDrag`).

/// The width and height of a tool's sheet on iPad; the system keeps it inside a smaller window.
enum ToolSheetSize {
    static let width: CGFloat = 760
    static let height: CGFloat = 1120
}

@available(iOS 18, *)
private struct ToolSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: ToolSheetSize.width, height: ToolSheetSize.height)
    }
}

private struct ToolSheet: ViewModifier {
    let detents: Set<PresentationDetent>
    let small: Bool

    func body(content: Content) -> some View {
        Group {
            if UIDevice.current.userInterfaceIdiom != .pad {
                content.presentationDetents(detents)
            } else if #available(iOS 18, *) {
                if small {
                    content.presentationDetents([.large]).presentationSizing(.form).presentationDragIndicator(.visible)
                } else {
                    content.presentationDetents([.large]).presentationSizing(ToolSizing()).presentationDragIndicator(.visible)
                        .background { SheetFill(size: CGSize(width: ToolSheetSize.width, height: ToolSheetSize.height)).accessibilityHidden(true) }
                }
            } else {
                content.presentationDetents([.large]).presentationDragIndicator(.visible)
            }
        }
        .closesByEscape()
    }
}

/// The size again, said to the sheet itself. A sheet that comes after a popover from the same page (Ask,
/// Mentions and the map from the card of a name) is given the system's small form instead of the size
/// asked for with `presentationSizing`.
struct SheetFill: UIViewRepresentable {
    let size: CGSize

    func makeUIView(context: Context) -> Filler { Filler() }
    func updateUIView(_ view: Filler, context: Context) {
        view.wanted = size
        view.setNeedsLayout()
    }

    final class Filler: UIView {
        var wanted = CGSize.zero

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Not while the sheet is itself being laid out.
            DispatchQueue.main.async { [weak self] in self?.fill() }
        }

        private func fill() {
            guard let window, wanted.width > 0 else { return }
            var next: UIResponder? = self
            while let responder = next, !(responder is UIViewController) { next = responder.next }
            guard var sheet = next as? UIViewController else { return }
            while let parent = sheet.parent { sheet = parent }
            guard sheet.presentingViewController != nil, sheet.modalPresentationStyle != .popover, !sheet.isBeingDismissed else { return }
            // In a narrow window a sheet is as wide as that, and the size is right already where it was listened to.
            let room = min(wanted.width, window.bounds.width - 60), width = sheet.view.bounds.width
            guard width < room - 20, width < window.bounds.width - 1, sheet.preferredContentSize != wanted else { return }
            sheet.preferredContentSize = wanted
        }
    }
}

/// Escape on a hardware keyboard, as the sheet's own button.
private struct EscapeCloses: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.background {
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// The sheet of a tool. `half`: on iPhone it opens at half height.
    func toolSheet(half: Bool = true) -> some View {
        modifier(ToolSheet(detents: half ? [.medium, .large] : [.large], small: false))
    }

    /// The sheet of a small thing; `detents` are for iPhone.
    func smallSheet(_ detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        modifier(ToolSheet(detents: detents, small: true))
    }

    func closesByEscape() -> some View { modifier(EscapeCloses()) }

    /// In a popover: a drag down from the top of what it shows closes it, as it closes a sheet.
    /// `fromBar`: it comes out of a button in a bar.
    func closesByDrag(_ on: Bool = true, fromBar: Bool = false) -> some View { modifier(DragCloses(on: on, fromBar: fromBar)) }
}

private struct DragCloses: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let on: Bool
    let fromBar: Bool

    /// From iPadOS 26 on, one out of a bar's button follows the finger and closes by itself.
    private var bySystem: Bool {
        if fromBar, #available(iOS 26, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        if on {
            content.background { if !bySystem { PopoverDrag(close: { dismiss() }).accessibilityHidden(true) } }.closesByEscape()
        } else {
            content
        }
    }
}

/// The drag itself, on the popover's own view. The system has none for one that hangs from a word. Whatever scrolls under the finger
/// has to be at its top, so that further down a drag only scrolls.
private struct PopoverDrag: UIViewRepresentable {
    let close: () -> Void

    func makeUIView(context: Context) -> Finder { Finder(close: close) }
    func updateUIView(_ view: Finder, context: Context) { view.close = close }
    static func dismantleUIView(_ view: Finder, coordinator: ()) { view.letGo() }

    final class Finder: UIView, UIGestureRecognizerDelegate {
        var close: () -> Void
        private let pan = UIPanGestureRecognizer()

        init(close: @escaping () -> Void) {
            self.close = close
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pan.addTarget(self, action: #selector(dragged(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = false
        }

        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            letGo()
            guard window != nil else { return }
            // The view of the controller this is shown by, which is all of the popover's content. Not asked
            // whether something presented it: while it is on its way in, that isn't certain yet.
            var root = superview
            while let view = root, !(view.next is UIViewController) { root = view.superview }
            root?.addGestureRecognizer(pan)
        }

        func letGo() { pan.view?.removeGestureRecognizer(pan) }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan, let root = pan.view else { return super.gestureRecognizerShouldBegin(g) }
            let closing = isClosing(in: root)
            PerfProbe.shared.record("popover.drag", closing ? 1 : 0)
            return closing
        }

        private func isClosing(in root: UIView) -> Bool {
            let speed = pan.velocity(in: root)
            guard PageClose.isDown(dx: speed.x, dy: speed.y) else { return false }
            var under = root.hitTest(pan.location(in: root), with: nil)
            while let view = under, view !== root {
                // A slider or a wheel has the finger to itself.
                if view is UISlider || view is UIPickerView { return false }
                if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
                   scroll.contentOffset.y > 1 - scroll.adjustedContentInset.top { return false }
                under = view.superview
            }
            return true
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func dragged(_ g: UIPanGestureRecognizer) {
            guard g.state == .ended, let root = g.view else { return }
            let closes = PageClose.commits(dy: g.translation(in: root).y, velocity: g.velocity(in: root).y)
            PerfProbe.shared.record("popover.close", closes ? 1 : 0)
            if closes { close() }
        }
    }
}
