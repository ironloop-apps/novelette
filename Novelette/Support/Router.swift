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

    func push(_ route: Route) {
        if let host { host.push(route) } else { path.append(route) }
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
    func push(_ route: Route)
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
    private let root: () -> Root

    init(@ViewBuilder _ root: @escaping () -> Root) { self.root = root }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) { root() }
            .environment(\.router, router)
    }
}

/// A link to a route: a NavigationLink in a SwiftUI stack, a button that asks the router in the UIKit one.
struct RouteLink<Label: View>: View {
    @Environment(\.router) private var router
    private let route: Route
    /// A list row: in the UIKit stack it draws the chevron a NavigationLink row has.
    private let row: Bool
    private let label: () -> Label

    init(_ route: Route, row: Bool = false, @ViewBuilder label: @escaping () -> Label) {
        self.route = route
        self.row = row
        self.label = label
    }

    var body: some View {
        if let router, router.isUIKit {
            Button { router.push(route) } label: {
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
