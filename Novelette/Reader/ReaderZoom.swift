import SwiftUI
import UIKit

// From iOS 18 the readers open with the system zoom transition, as Apple Books opens a book: out
// of the cover that was tapped, and closed by swiping down, which the system provides. The readers
// are presented by UIKit (see ReaderPresenter), whose zoom needs a UIView to zoom out of. The
// Library grid's covers are UIKit cells already; a SwiftUI screen marks its cover with a small
// UIKit view under it, registered by an id, and passes that id with the request. With no marked
// source on screen (a context menu, a cover scrolled away) the system uses its fallback transition.

/// The marked covers on screen, by id. Held weakly: a cover that leaves the screen drops out.
@MainActor
final class ReaderZoomSources {
    static let shared = ReaderZoomSources()
    private let views = NSMapTable<NSString, UIView>.strongToWeakObjects()

    func set(_ view: UIView, for id: String) {
        views.setObject(view, forKey: id as NSString)
    }

    func remove(_ view: UIView, for id: String) {
        if views.object(forKey: id as NSString) === view { views.removeObject(forKey: id as NSString) }
    }

    /// The zoom source id of a chapter row in a novel's chapter list.
    nonisolated static func chapter(_ id: String) -> String { "chapter." + id }

    /// Sources found when asked, for lists whose cells are reused: the row showing that item now.
    private var finders: [String: () -> UIView?] = [:]

    func setFinder(for id: String, _ find: @escaping () -> UIView?) {
        finders[id] = find
    }

    /// The marked view for an id, in a window or not: a page over it takes it out of there.
    func marked(_ id: String?) -> UIView? { id.flatMap { views.object(forKey: $0 as NSString) } }

    /// The marked view for an id, if it is in a window now.
    func view(for id: String?) -> UIView? {
        guard let id else { return nil }
        if let find = finders[id] {
            guard let view = find(), view.window != nil else { return nil }
            return view
        }
        guard let view = views.object(forKey: id as NSString), view.window != nil else { return nil }
        return view
    }
}

extension View {
    /// Marks the view a reader zooms out of, and back into when it closes.
    func readerZoomSource(_ id: String) -> some View {
        background { ReaderZoomMarker(id: id).allowsHitTesting(false).accessibilityHidden(true) }
    }
}

/// An empty UIKit view the size of the cover it sits under.
private struct ReaderZoomMarker: UIViewRepresentable {
    let id: String

    func makeUIView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.id = id
        return view
    }

    func updateUIView(_ view: MarkerView, context: Context) {
        view.id = id
    }

    static func dismantleUIView(_ view: MarkerView, coordinator: ()) {
        view.id = nil
    }

    final class MarkerView: UIView {
        var id: String? {
            didSet {
                guard id != oldValue else { return }
                if let oldValue { ReaderZoomSources.shared.remove(self, for: oldValue) }
                register()
            }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            register()
        }

        /// Registered whenever it is on screen, so the cover showing now wins over an older one.
        private func register() {
            guard let id, window != nil else { return }
            ReaderZoomSources.shared.set(self, for: id)
        }
    }
}
