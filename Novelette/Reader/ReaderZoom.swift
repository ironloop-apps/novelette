import SwiftUI

// From iOS 18 the readers open with the system zoom transition, as Apple Books opens a
// book: out of the cover that was tapped, and closed by swiping down, which the system
// provides. The namespace lives at the app root, where the readers are presented; a screen
// that opens a reader marks its cover with an id and passes that id with the request.

private struct ReaderZoomKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    /// The app root's namespace for reader zoom sources.
    var readerZoom: Namespace.ID? {
        get { self[ReaderZoomKey.self] }
        set { self[ReaderZoomKey.self] = newValue }
    }
}

extension View {
    /// Marks the view a reader zooms out of, and back into when it closes.
    @ViewBuilder
    func readerZoomSource(_ id: String, in namespace: Namespace.ID?) -> some View {
        if #available(iOS 18, *) {
            if let namespace {
                matchedTransitionSource(id: id, in: namespace)
            } else {
                self
            }
        } else {
            self
        }
    }

    /// The zoom on a presented reader. With no marked source on screen (the library grid is
    /// UIKit, a context menu has no cover) the system uses its fallback transition instead.
    /// Before iOS 18 it is a plain full-screen cover, closed with its close button.
    @ViewBuilder
    func readerZoomTransition(_ source: String?, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18, *) {
            navigationTransition(.zoom(sourceID: source ?? "reader.unmarked", in: namespace))
        } else {
            self
        }
    }
}
