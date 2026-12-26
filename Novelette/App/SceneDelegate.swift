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

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let delegate = UIApplication.shared.delegate as? AppDelegate
        let app = delegate?.app ?? AppModel()
        delegate?.app = app
        self.app = app

        let window = UIWindow(windowScene: scene)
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
        app.scenePhase = .inactive
        app.downloads.resume()
        app.watchConnection()
        // A tap on a notification leads somewhere else.
        if connectionOptions.notificationResponse == nil { app.reopenBook() }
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
        app?.scenePhase = phase
        if phase == .background { app?.rememberOpenBook() }
        lock?.phaseChanged(to: phase)
    }
}
