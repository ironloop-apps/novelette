import SwiftUI
import UIKit

/// The window, as Aidoku sets it up: a UIKit tab bar controller at the root. The appearance
/// (Display & Theme → Appearance) and accent colour are the window's, so every screen, sheet and
/// reader follows them, and the scene's lifecycle drives the app lock and the returns to the app.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var app: AppModel?
    private var lock: AppLock?
    private var defaultsWatch: NSObjectProtocol?
    private var appliedAppearance: String?
    private var appliedAccent: String?
    private var seen = false
    private var reopens = false
    private var comingBack = false
    /// Shown since it was last left. Passed by in the app switcher only, it stands as the system's pictures
    /// need it, and what was noted before is still what it was left as.
    private var shownSince = true

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let delegate = UIApplication.shared.delegate as? AppDelegate
        let app = delegate?.app ?? AppModel()
        delegate?.app = app
        self.app = app

        let window = AppWindow(windowScene: scene)
        // The tours can't put the app beside another one: they ask for a window as narrow as that.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiTesting"), let i = arguments.firstIndex(of: "-windowWidth"), i + 1 < arguments.count, let width = Double(arguments[i + 1]) {
            window.frame.size.width = CGFloat(width)
            // One as narrow as a phone is laid out as on one.
            if width < 500 { window.traitOverrides.horizontalSizeClass = .compact }
        }
        window.rootViewController = RootTabBarController(app: app)
        self.window = window
        applyAppearance()
        window.makeKeyAndVisible()
        defaultsWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        }

        // After the window, so the lock covers it from the first frame when it is on.
        lock = AppLock(app: app, scene: scene)
        // Started where nobody sees it, to refresh or by a push, it is away until it is shown.
        app.scenePhase = UIApplication.shared.applicationState == .background ? .background : .inactive
        app.downloads.resume()
        app.watchConnection()
        // A tap on a notification leads somewhere else. Opened once the app is shown: unseen, the reader would
        // grow out of a cover that was never laid out.
        reopens = connectionOptions.notificationResponse == nil
        // Updates and History load alongside the library rather than when first opened.
        Task { await app.preloadFeeds() }
        Task { await app.loadLibrary() }
    }

    /// Light, dark or the system's, and the accent colour, from Display & Theme.
    private func applyAppearance() {
        guard let window else { return }
        let defaults = UserDefaults.standard
        let appearance = defaults.string(forKey: "app.appearance") ?? "system"
        if appearance != appliedAppearance {
            appliedAppearance = appearance
            window.overrideUserInterfaceStyle = appearance == "light" ? .light : appearance == "dark" ? .dark : .unspecified
        }
        let accent = defaults.string(forKey: "app.accent") ?? ""
        if accent != appliedAccent {
            appliedAccent = accent
            // Nil is the app's own accent colour (the asset catalogue's).
            window.tintColor = accent.isEmpty ? nil : UIColor(hexString: accent)
        }
    }

    // The scene's lifecycle, read as SwiftUI's scene phases: leaving goes inactive then to the
    // background; coming back goes inactive then active.

    func sceneWillResignActive(_ scene: UIScene) { phase(.inactive) }
    func sceneDidEnterBackground(_ scene: UIScene) { phase(.background) }
    func sceneWillEnterForeground(_ scene: UIScene) { phase(.inactive) }
    func sceneDidBecomeActive(_ scene: UIScene) { phase(.active) }

    private func phase(_ phase: ScenePhase) {
        // iOS also starts the app where nobody sees it, to refresh: the first time it is shown is a return too.
        let wasAway = app?.scenePhase == .background || !seen
        app?.scenePhase = phase
        let root = window?.rootViewController as? RootTabBarController
        if phase == .background {
            comingBack = false
        } else {
            seen = true
            if wasAway { comingBack = true }
            if comingBack {
                (window as? AppWindow)?.touched = false
                root?.cameBack()
            }
            if phase == .active { comingBack = false; shownSince = true }
            // Once it is there, and a tapped notification has had its turn.
            if reopens, phase == .active { reopens = false; DispatchQueue.main.async { [weak self] in self?.app?.reopenBook() } }
        }
        if phase == .background {
            app?.rememberOpenBook()
            app?.openedByNotification = false
            if shownSince { root?.wentAway() }
            shownSince = false
        }
        if phase == .background { SwitcherPictures.take(window) }
        lock?.phaseChanged(to: phase)
    }
}

/// The app's own window. From iOS 26 on something can ask it to close: with a reader open, also one that is
/// still loading, that closes instead. ⌘W comes from the menu (see AppDelegate).
final class AppWindow: UIWindow {
    /// Since the app came back: from then on the page is the reader's to move.
    var touched = false

    override func sendEvent(_ event: UIEvent) {
        if !touched {
            switch event.type {
            case .touches, .scroll, .transform: touched = true
            // A key pressed, not one let go: the ⌘ of ⌘-Tab comes up after the return.
            case .presses: touched = (event as? UIPressesEvent)?.allPresses.contains { $0.phase == .began } ?? false
            default: break
            }
        }
        // For the tours: every key that comes with Command, also one that nobody answers.
        if let event = event as? UIPressesEvent {
            for case let key? in event.allPresses.filter({ $0.phase == .began }).map(\.key) where key.modifierFlags.contains(.command) {
                PerfProbe.shared.key("raw \(key.charactersIgnoringModifiers)")
            }
        }
        super.sendEvent(event)
    }

    private var reader: ReaderHostingController? {
        var top = rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let reader = top as? ReaderHostingController, reader.isBare, !reader.isBeingDismissed else { return nil }
        return reader
    }

    /// False without one, or with something open over it.
    func closeReader() -> Bool {
        guard let close = reader?.close else { return false }
        close()
        return true
    }

    @available(iOS 26.0, *)
    override func performClose(_ sender: Any?) {
        let closed = closeReader()
        PerfProbe.shared.key("window close: \(closed)")
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if #available(iOS 26.0, *), action == #selector(performClose(_:)) { return reader != nil }
        return super.canPerformAction(action, withSender: sender)
    }
}
