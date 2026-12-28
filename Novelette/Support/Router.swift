import SwiftUI
import UIKit

/// Opens a Route from any screen, whichever kind of stack the screen is in. The Library tab is a
/// UIKit navigation controller (as Aidoku's is), where SwiftUI's NavigationLink and
/// navigationDestination do nothing; the other tabs are SwiftUI NavigationStacks hosted as the
/// UIKit tab bar controller's tabs. Screens ask the router, and it pushes onto the stack they are in.
@MainActor
@Observable
final class Router {
    /// The SwiftUI stack's path. Unused in the UIKit stack.
    var path = NavigationPath()
    /// Set for the Library's UIKit stack, which pushes hosted pages itself.
    @ObservationIgnored weak var host: RouteHost?

    var isUIKit: Bool { host != nil }

    /// `source`: the cover it comes from (`routeZoomSource`). A novel's and a book's page always grow out of
    /// something, also without one: only so do they close under the finger, dragged down or to the right.
    func push(_ route: Route, from source: String? = nil) {
        if let host { host.push(route, from: source) } else if route.zooms { path.append(ZoomedRoute(route: route, source: source ?? "")) } else { path.append(route) }
    }

    /// The tab bar is UIKit's (see RootTabBarController), so pages in either kind of stack hide it
    /// through UIKit rather than SwiftUI's toolbar modifier.
    func setTabBarHidden(_ hidden: Bool) {
        if let host { host.setTabBarHidden(hidden) } else { RootTabBarController.current?.hideTabBar(hidden) }
    }
}

/// A UIKit navigation controller that pushes routes as hosted SwiftUI pages.
@MainActor
protocol RouteHost: AnyObject {
    func push(_ route: Route, from source: String?)
    func setTabBarHidden(_ hidden: Bool)
}

private struct RouterKey: EnvironmentKey {
    static let defaultValue: Router? = nil
}

extension EnvironmentValues {
    /// The router of the stack the screen is in.
    var router: Router? {
        get { self[RouterKey.self] }
        set { self[RouterKey.self] = newValue }
    }
}

/// A NavigationStack whose screens can also push through the router.
struct RoutedStack<Root: View>: View {
    @State private var router = Router()
    /// The stack's zoom namespace: a page pushed from a cover grid zooms out of the tapped cover.
    @Namespace private var zoom
    private let root: () -> Root

    init(@ViewBuilder _ root: @escaping () -> Root) { self.root = root }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            root().navigationDestination(for: ZoomedRoute.self) { zoomed in
                routeDestination(zoomed.route).modifier(ZoomDestination(source: zoomed.source, namespace: zoom))
            }
        }
        .environment(\.router, router)
        .environment(\.routeZoomNamespace, zoom)
    }
}

/// A route pushed out of a cover: the cover's zoom source id travels with it, so the page zooms out
/// of the card that was tapped even when the same novel shows twice in the stack.
struct ZoomedRoute: Hashable {
    let route: Route
    let source: String
}

/// The cover a RouteLink with zoom marks as its page's zoom source (see `routeZoomSource()`).
struct RouteZoomMark {
    let id: String
    /// Nil in the Library's UIKit stack, which finds its covers by their id.
    let namespace: Namespace.ID?
}

private struct RouteZoomNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private struct RouteZoomMarkKey: EnvironmentKey {
    static let defaultValue: RouteZoomMark? = nil
}

extension EnvironmentValues {
    /// The SwiftUI stack's zoom namespace; nil in the Library's UIKit stack.
    var routeZoomNamespace: Namespace.ID? {
        get { self[RouteZoomNamespaceKey.self] }
        set { self[RouteZoomNamespaceKey.self] = newValue }
    }

    var routeZoomMark: RouteZoomMark? {
        get { self[RouteZoomMarkKey.self] }
        set { self[RouteZoomMarkKey.self] = newValue }
    }
}

private struct ZoomDestination: ViewModifier {
    let source: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.navigationTransition(.zoom(sourceID: source, in: namespace))
        } else {
            content
        }
    }
}

private struct RouteZoomSource: ViewModifier {
    @Environment(\.routeZoomMark) private var mark
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if let mark {
            if mark.namespace == nil {
                content.readerZoomSource(mark.id)
            } else if #available(iOS 18.0, *), let namespace = mark.namespace {
                content.matchedTransitionSource(id: mark.id, in: namespace) { source in
                    source.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
            } else {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    /// Marks this view (a card's cover) as the zoom source of the RouteLink it sits in.
    func routeZoomSource(cornerRadius: CGFloat) -> some View { modifier(RouteZoomSource(cornerRadius: cornerRadius)) }
}

/// A list row's main part, opening a route without the chevron a NavigationLink draws: for rows
/// with buttons of their own at the trailing edge, where the chevron would land in the middle.
struct RowLink<Label: View>: View {
    @Environment(\.router) private var router
    @Environment(\.routeZoomNamespace) private var zoomNamespace
    let route: Route
    @ViewBuilder let label: () -> Label
    @State private var zoomID = UUID().uuidString

    var body: some View {
        Button { router?.push(route, from: zoomID) } label: {
            label()
                .environment(\.routeZoomMark, RouteZoomMark(id: zoomID, namespace: zoomNamespace))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A row's page from its long-press menu, which has the row's other actions.
struct OpenNovelButton: View {
    @Environment(\.router) private var router
    let id: String
    let title: String

    var body: some View {
        Button { router?.push(.novel(id: id, title: title)) } label: { Label("Open Novel", systemImage: "text.book.closed") }
    }
}

extension View {
    /// The symbol of a button at the end of a row, with room for a finger around it.
    func rowButton() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}

/// A link to a route: a NavigationLink in a SwiftUI stack, a button that asks the router in the UIKit one.
struct RouteLink<Label: View>: View {
    @Environment(\.router) private var router
    @Environment(\.routeZoomNamespace) private var zoomNamespace
    private let route: Route
    /// A list row: in the UIKit stack it draws the chevron a NavigationLink row has.
    private let row: Bool
    /// Zoom the page out of the label's cover (marked with `routeZoomSource`), as Aidoku's grids do.
    private let zoom: Bool
    @State private var zoomID = UUID().uuidString
    private let label: () -> Label

    init(_ route: Route, row: Bool = false, zoom: Bool = false, @ViewBuilder label: @escaping () -> Label) {
        self.route = route
        self.row = row
        self.zoom = zoom
        self.label = label
    }

    var body: some View {
        if let router, router.isUIKit {
            Button { router.push(route, from: zoomID) } label: {
                if row {
                    HStack {
                        label()
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.primary)
                    .contentShape(Rectangle())
                } else {
                    label()
                }
            }
            .environment(\.routeZoomMark, RouteZoomMark(id: zoomID, namespace: nil))
        } else if zoom || route.zooms, let zoomNamespace {
            NavigationLink(value: ZoomedRoute(route: route, source: zoomID)) {
                label().environment(\.routeZoomMark, RouteZoomMark(id: zoomID, namespace: zoomNamespace))
            }
        } else {
            NavigationLink(value: route, label: label)
        }
    }
}

extension View {
    /// Hides the tab bar, as Photos does while selecting, in either kind of stack.
    func hidesTabBar(_ hidden: Bool) -> some View { modifier(HidesTabBar(hidden: hidden)) }
}

private struct HidesTabBar: ViewModifier {
    @Environment(\.router) private var router
    let hidden: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: hidden) { _, new in router?.setTabBarHidden(new) }
            .onAppear { if hidden { router?.setTabBarHidden(true) } }
            .onDisappear { if hidden { router?.setTabBarHidden(false) } }
    }
}
