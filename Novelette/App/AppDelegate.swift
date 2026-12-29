import SwiftUI
import UIKit
import UserNotifications

/// The app's entry point. The shell is UIKit, as Aidoku's is: the scene delegate (see
/// SceneDelegate, named in Info.plist's scene manifest) puts a tab bar controller at the window's
/// root, so every navigation controller is UIKit's own and nothing SwiftUI manages bars above it.
///
/// Push: the server delivers through Expo's push service, which takes an Expo token.
/// A native app can still get one by exchanging its raw APNs token over HTTPS, so the
/// server side needs no change. The Expo project id comes from the server (or Settings →
/// Notifications when it doesn't say), never from this repository.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// The one app model, made at launch (also a background launch, as the SwiftUI App made it
    /// before) and shared by the scene's screens.
    var app: AppModel?

    override init() {
        // On CI, XCTest logs heavily from inside the app to a slowly drained terminal: the main
        // thread stands still for as long as a write blocks, and UI queries time out.
        if ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            let log = NSTemporaryDirectory() + "novelette-uitest.log"
            freopen(log, "a", stderr)
            freopen(log, "a", stdout)
        }
        super.init()
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        app = MainActor.assumeIsolated { AppModel() }
        if #available(iOS 26.0, *) {
            // Find stays: taken out, the first ⌘F after a launch came to nothing (see `buildMenu`).
            let menu = UIMainMenuSystem.Configuration()
            menu.textFormattingPreference = .removed
            // Comes with asking for a menu of one's own, and there is none here.
            menu.inspectorPreference = .removed
            UIMainMenuSystem.shared.setBuildConfiguration(menu)
        }
        UNUserNotificationCenter.current().delegate = self
        if !ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            MainActor.assumeIsolated { BackgroundRefresh.register() }
        }
        return true
    }

    /// Keys that are also in the system's own menus could come to nothing on an iPad: the first ⌘F in a book, ⌘W
    /// while a chapter loads. What the pages do themselves is out of those menus, and Close has a taker that is
    /// always there. The app changes them, not a page: they are there before any page is.
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        // Ours in the place of the system's, as with Close: with the menu taken out, the system still kept the
        // first ⌘F for itself, though the page had the keys and a ⌘F of its own.
        let find = UIKeyCommand(title: "Find", action: #selector(findFront(_:)), input: "f", modifierFlags: .command)
        if builder.menu(for: .find) != nil {
            builder.replaceChildren(ofMenu: .find) { _ in [find] }
        } else {
            builder.insertChild(UIMenu(options: .displayInline, children: [find]), atEndOfMenu: .edit)
        }
        // ⌘T, ⌘+ and ⌘-: for text one writes with styles, which there is none of here.
        if builder.menu(for: .format) != nil { builder.remove(menu: .format) }
        guard builder.menu(for: .close) != nil else { return }
        builder.replaceChildren(ofMenu: .close) { _ in
            [UIKeyCommand(title: "Close", action: #selector(closeFront(_:)), input: "w", modifierFlags: .command)]
        }
    }

    /// These are for the whole app, and nothing under the lock hears a key.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if [#selector(findFront(_:)), #selector(closeFront(_:)), #selector(find(_:))].contains(action) {
            return !LockCover.shared.isShown
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// The system's own Find, should ⌘F still come as that, with nobody holding the keys.
    override func find(_ sender: Any?) { findFront(sender) }

    /// The page that has the keys, or else the search of whatever is in front.
    @objc private func findFront(_ sender: Any?) {
        PerfProbe.shared.key("menu Find")
        guard !LockCover.shared.isShown else { return }
        var holder = UIResponder.first
        while let page = holder {
            if let page = page as? FindsWords, page.canFind { return page.find(sender) }
            holder = page.next
        }
        RootTabBarController.current?.find(sender)
    }

    /// The end of the way of a key nobody took: a ⌘F the menu let pass is still one.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: \.isFind) else { return super.pressesBegan(presses, with: event) }
        PerfProbe.shared.key("passed on")
        findFront(nil)
    }

    /// An open reader, or else what the system closes.
    @objc private func closeFront(_ sender: Any?) {
        guard !LockCover.shared.isShown else { return }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        let closed = windows.contains { ($0 as? AppWindow)?.closeReader() == true }
        PerfProbe.shared.key("menu Close: \(closed)")
        if !closed, #available(iOS 26.0, *) {
            UIApplication.shared.sendAction(#selector(UIResponder.performClose(_:)), to: nil, from: sender, for: nil)
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in await app?.push.didReceiveAPNs(token: hex) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in app?.push.status = "Registration failed: \(error.localizedDescription)" }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard let event = LiveEvent.push(notification.request.content.userInfo) else { return [.banner, .list, .sound] }
        return await MainActor.run {
            // Whoever waits for it is told, also when the live connection is down.
            if let live = app?.api.live { Task { await live.received(event) } }
            // Its sheet is open, or the open book says so itself over the page.
            return AnswersOnScreen.shows(event.type) || AnswersOnScreen.announced?(event.id) == true ? [] : [.banner, .list, .sound]
        }
    }

    /// At once, not on a later turn: the last book must not open over what was tapped.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        // Expo nests custom data under "body"; accept it at the top level as well.
        let data = (info["body"] as? [String: Any]) ?? (info as? [String: Any]) ?? [:]
        let novel = data["novelId"] as? String, event = novel == nil ? LiveEvent.push(info) : nil
        let open = { @MainActor [weak self] in
            self?.app?.openedByNotification = true
            if let novel { self?.app?.openNovelFromPush = novel } else if let event { self?.app?.openAnswerFromPush = event }
        }
        if Thread.isMainThread { MainActor.assumeIsolated { open() } } else { DispatchQueue.main.async { open() } }
        done()
    }
}

@MainActor
@Observable
final class PushManager {
    private let defaults: UserDefaults
    @ObservationIgnored weak var app: AppModel?
    var status = ""
    var registeredToken: String? { didSet { defaults.set(registeredToken, forKey: "push.token") } }
    var projectId: String { didSet { defaults.set(projectId, forKey: "push.projectId") } }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        projectId = defaults.string(forKey: "push.projectId") ?? ""
        registeredToken = defaults.string(forKey: "push.token")
        removing = defaults.string(forKey: "push.removing")
    }

    /// A token turned off here that the server may still have: asked to forget it again until it has.
    private var removing: String? { didSet { defaults.set(removing, forKey: "push.removing"); removals += 1 } }
    /// Each change of `removing`: the answer to an older removal doesn't settle a newer one.
    @ObservationIgnored private var removals = 0

    var isRegistered: Bool { registeredToken != nil }

    /// The old app's registration may still bring alerts: this app hasn't taken it over yet, and
    /// can't end it before it has.
    var oldAlertsMayArrive: Bool { !isRegistered && defaults.bool(forKey: "push.carryOver") }

    /// The app is on screen. It puts no number on its icon and plans no alerts of its own: what
    /// there is of either was left by the old app, or by a push that has been seen by now.
    func tidy() {
        let center = UNUserNotificationCenter.current()
        center.setBadgeCount(0)
        center.removeAllPendingNotificationRequests()
    }

    func enable() async {
        await findProject()
        guard !projectId.trimmingCharacters(in: .whitespaces).isEmpty else {
            status = "Add the push project id first."
            return
        }
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])) ?? false
        guard granted else { status = "Notifications are turned off for Novelette in iOS Settings."; return }
        status = "Registering…"
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Asks the server for the project id, unless one is known already.
    func findProject() async {
        guard projectId.trimmingCharacters(in: .whitespaces).isEmpty, let app else { return }
        if let id = try? await app.api.pushProjectId() { projectId = id }
    }

    /// The old app had alerts allowed: register again without asking. Tried at each launch
    /// until it works.
    func carryOver() async {
        guard defaults.bool(forKey: "push.carryOver") else { return }
        if !isRegistered {
            guard await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized else { return }
            return await enable()
        }
        defaults.removeObject(forKey: "push.carryOver")
    }

    func disable() async {
        // Turned off on purpose: the old app's setting must not turn them on again at launch.
        defaults.removeObject(forKey: "push.carryOver")
        guard let token = registeredToken else { return }
        removing = token
        registeredToken = nil
        status = "Push notifications are off."
        await finishRemoval()
    }

    /// Tells the server to forget a token turned off. Tried again each time the app can reach it, until
    /// the server has answered (or says it never knew the token).
    func finishRemoval() async {
        // One removal at a time: a second caller waits for the one on its way, then sees what is left.
        while let removal { await removal.value }
        guard removing != nil else { return }
        // It clears itself, so whoever waited finds either nothing or the next one, never this one again.
        let run = Task { await removeOnServer(); removal = nil }
        removal = run
        await run.value
    }

    @ObservationIgnored private var removal: Task<Void, Never>?
    /// The token being registered again on purpose, which a removal on its way must not undo.
    private var registering: String?

    private func removeOnServer() async {
        guard let token = removing, let app, app.credentials.isComplete, registeredToken != token else { return }
        let server = app.credentials.baseURL, asked = removals
        do {
            try await app.api.unregisterDevice(token: token)
            // Another server by now: this one's sign-in is gone, and nothing is registered there.
            guard server == app.credentials.baseURL else { return }
            if removing == token {
                if removals == asked { removing = nil }
            } else if registering == token || registeredToken == token {
                // Registered again while it was on its way: the server may have taken it after that, so it is told again.
                try? await app.api.registerDevice(token: token)
            }
        } catch {
            if FinishQueue.isRefused(error), removing == token, removals == asked, server == app.credentials.baseURL { removing = nil }
        }
    }

    /// The sign-in is about to be replaced by another server's: this device is taken off the old one while
    /// its sign-in still works, and registers anew with the next.
    func leaveServer(_ old: Credentials, transport: Transport) {
        // A removal still waiting belongs to the old server too.
        guard let token = registeredToken ?? removing, old.isComplete else { return }
        registeredToken = nil
        removing = nil
        status = ""
        let gone = APIClient(transport: transport, credentials: old)
        Task { try? await gone.unregisterDevice(token: token) }
    }

    func didReceiveAPNs(token: String) async {
        guard let app else { return }
        struct Body: Encodable {
            let type = "apns"; let deviceId: String; let development = false
            let projectId: String; let appId: String; let deviceToken: String
        }
        struct Reply: Decodable { struct D: Decodable { let expoPushToken: String }; let data: D }
        do {
            var request = URLRequest(url: URL(string: "https://exp.host/--/api/v2/push/getExpoPushToken")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(Body(
                deviceId: (LegacyApp.pushDeviceID ?? UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString).lowercased(),
                projectId: projectId.trimmingCharacters(in: .whitespaces),
                appId: Bundle.main.bundleIdentifier ?? "", deviceToken: token))
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                status = "The push service refused this device. Try again later."
                return
            }
            let expo = try JSONDecoder().decode(Reply.self, from: data).data.expoPushToken
            // Before the request: a removal of this token on its way must not take the new registration.
            if removing == expo { removing = nil }
            registering = expo
            defer { registering = nil }
            try await app.api.registerDevice(token: expo)
            registeredToken = expo
            defaults.removeObject(forKey: "push.carryOver")
            status = "Registered for new-chapter alerts."
        } catch {
            status = "Could not register: \(error.localizedDescription)"
        }
    }
}
