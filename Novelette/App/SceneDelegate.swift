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
    func sceneDidBecomeActive(_ scene: UIScene) {
        phase(.active)
        if ProcessInfo.processInfo.arguments.contains("-switchProbe"), let window { SwitchProbe.show(in: window) }
    }

    private func phase(_ phase: ScenePhase) {
        app?.scenePhase = phase
        if phase == .background { app?.rememberOpenBook() }
        lock?.phaseChanged(to: phase)
    }
}

/// The app's own window. From iOS 26 on something can ask it to close: with a reader open, also one that is
/// still loading, that closes instead. ⌘W comes from the menu (see AppDelegate).
final class AppWindow: UIWindow {
    override func sendEvent(_ event: UIEvent) {
        // For the tours: every key that comes with Command, also one that nobody answers.
        if let event = event as? UIPressesEvent {
            for case let key? in event.allPresses.filter({ $0.phase == .began }).map(\.key) where key.modifierFlags.contains(.command) {
                PerfProbe.shared.key("raw \(key.charactersIgnoringModifiers)")
            }
        }
        let came = CACurrentMediaTime()
        super.sendEvent(event)
        if ProcessInfo.processInfo.arguments.contains("-switchProbe") {
            let done = CACurrentMediaTime()
            for touch in event.type == .touches ? Array(event.allTouches ?? []) : [] where touch.phase == .began || touch.phase == .ended || touch.phase == .cancelled {
                PerfProbe.shared.key("T\(touch.phase.rawValue) y\(Int(touch.location(in: nil).y)) late\(Int((came - touch.timestamp) * 1000)) took\(Int((done - came) * 1000)) ts\(Int(touch.timestamp * 1000) % 100000)")
            }
            SwitchProbe.note(event)
        }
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

/// Throwaway: a switch with nothing of this app around it, and what becomes of every touch on any switch.
@MainActor
enum SwitchProbe {
    private static var host: UIViewController?
    private static var touches = 0
    private struct Bare: View {
        @State private var on = false
        var body: some View { Toggle("probe.swiftui", isOn: $on).labelsHidden().accessibilityIdentifier("probe.swiftui") }
    }
    static func show(in window: UIWindow) {
        _ = MainStacks.shared
        guard host == nil, ProcessInfo.processInfo.arguments.contains("-switchBare") else { return }
        let bare = UISwitch(frame: CGRect(x: 60, y: 420, width: 63, height: 28))
        bare.accessibilityIdentifier = "probe.bare"
        window.addSubview(bare)
        let host = UIHostingController(rootView: Bare())
        host.view.frame = CGRect(x: 60, y: 500, width: 90, height: 44)
        host.view.backgroundColor = .clear
        window.addSubview(host.view)
        self.host = host
    }
    /// Gaps of the main thread longer than 30 ms in the 600 ms after a finger came down.
    static func beat(ms: Int, last: CFTimeInterval) {
        guard ms < 600 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) {
            let now = CACurrentMediaTime(), gap = Int((now - last) * 1000)
            if gap > 30 { PerfProbe.shared.key("GAP \(gap) after \(ms)") }
            beat(ms: ms + max(gap, 1), last: now)
        }
    }
    static func note(_ event: UIEvent) {
        guard event.type == .touches else { return }
        for touch in event.allTouches ?? [] where touch.phase != .moved && touch.phase != .stationary {
            var view = touch.view
            while let v = view, !(v is UISwitch) { view = v.superview }
            let name = touch.phase == .began ? "began" : touch.phase == .ended ? "ended" : touch.phase == .cancelled ? "CANCELLED" : "other"
            let busy = (touch.gestureRecognizers ?? []).filter { $0.state != .possible && $0.state != .failed }
                .map { "\(type(of: $0))@\($0.view.map { String(describing: type(of: $0)).prefix(28) } ?? "-"):\($0.state.rawValue)" }
            let on = (view as? UISwitch).map { "on=\($0.isOn) enabled=\($0.isEnabled)" } ?? "not a switch: \(touch.view.map { String(describing: type(of: $0)).prefix(40) } ?? "gone")"
            var scroll = "", up = touch.view
            while let v = up {
                if let list = v as? UIScrollView { scroll += " \(String(describing: type(of: list)).prefix(18)) y\(Int(list.contentOffset.y)) t\(list.isTracking) d\(list.isDragging) c\(list.isDecelerating) p\(list.panGestureRecognizer.state.rawValue)" }
                up = v.superview
            }
            guard view is UISwitch || touch.view == nil || touch.phase == .cancelled else { return }
            PerfProbe.shared.key("\(name) \(on)\(scroll) at \(Int(touch.location(in: nil).x)),\(Int(touch.location(in: nil).y)) [\(busy.joined(separator: ","))]")
            if let on = view as? UISwitch, touch.phase == .began {
                let list = sequence(first: on as UIView, next: { $0.superview }).first { $0 is UICollectionView } as? UICollectionView
                _ = list
                SwitchProbe.beat(ms: 0, last: CACurrentMediaTime())
                MainStacks.shared.record()
                touches += 1
                if touches % 6 == 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { PerfProbe.shared.key(MainStacks.shared.told()) } }
                let id = UIAction.Identifier("probe")
                on.removeAction(identifiedBy: id, for: .valueChanged)
                on.addAction(UIAction(identifier: id) { action in PerfProbe.shared.key("CHANGED to \((action.sender as? UISwitch)?.isOn == true)") }, for: .valueChanged)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak on] in
                    PerfProbe.shared.key("later \(on.map { "\($0.isOn) window=\($0.window != nil)" } ?? "gone")")
                }
            }
        }
    }
}

/// Throwaway: where the main thread is, every 4 ms for the 300 ms after a finger came down.
final class MainStacks: @unchecked Sendable {
    static let shared = MainStacks()
    private let main = mach_thread_self()
    private let lock = NSLock()
    private var stacks: [[UInt]] = []
    func record() {
        let main = main
        Thread.detachNewThread { [self] in
            let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: 160)
            defer { buffer.deallocate() }
            for _ in 0..<75 {
                usleep(4000)
                var n = 0
                defer { _ = n }
                guard thread_suspend(main) == KERN_SUCCESS else { continue }
#if arch(arm64)
                var state = arm_thread_state64_t()
                var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
                let ok = withUnsafeMutablePointer(to: &state) { p in
                    p.withMemoryRebound(to: natural_t.self, capacity: Int(size)) { thread_get_state(main, ARM_THREAD_STATE64, $0, &size) }
                }
                if ok == KERN_SUCCESS {
                    buffer[0] = UInt(state.__pc); n = 1
                    var fp = UInt(state.__fp)
                    while n < 160, fp > 0x1000, fp % 8 == 0, let frame = UnsafePointer<UInt>(bitPattern: fp) {
                        let up = frame[0], back = frame[1]
                        if back < 0x1000 { break }
                        buffer[n] = back; n += 1
                        if up <= fp { break }
                        fp = up
                    }
                }
#endif
                thread_resume(main)
                let stack = (0..<n).map { buffer[$0] }
                lock.lock(); stacks.append(stack); lock.unlock()
            }
        }
    }
    /// Every function that was on the stack in at least a tenth of the busy samples, outermost first.
    func told() -> String {
        lock.lock(); let all = stacks; stacks = []; lock.unlock()
        func name(_ a: UInt) -> String {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: a), &info) != 0 else { return "?" }
            let file = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
            return "\(file)`\(info.dli_sname.map { String(String(cString: $0).prefix(110)) } ?? "?")"
        }
        var count: [String: Int] = [:], depth: [String: Int] = [:], leaf: [String: Int] = [:], idle = 0
        for stack in all {
            let names = stack.map(name)
            if names.prefix(3).contains(where: { $0.contains("mach_msg") }) && names.prefix(8).contains(where: { $0.contains("CFRunLoopServiceMachPort") }) { idle += 1; continue }
            leaf[names.first ?? "?", default: 0] += 1
            for (i, n) in names.reversed().enumerated() where depth[n] == nil || i < depth[n]! { depth[n] = i }
            for n in Set(names) { count[n, default: 0] += 1 }
        }
        let busy = all.count - idle
        let rows = count.filter { $0.value * 12 >= max(busy, 1) }.sorted { (depth[$0.key]!, -$0.value) < (depth[$1.key]!, -$1.value) }.prefix(230)
        return "STACKS all \(all.count) idle \(idle) ## " + rows.map { "\(depth[$0.key]!) \($0.value) \($0.key)" }.joined(separator: " ## ")
            + " ## LEAVES " + leaf.sorted { $0.value > $1.value }.prefix(25).map { "\($0.value) \($0.key)" }.joined(separator: " ## ")
    }
}
