import SwiftUI
import LocalAuthentication

@main
struct NoveletteApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .onAppear { delegate.app = app }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @State private var tab = "library"
    @State private var locked = true
    @State private var obscured = false
    @State private var backgroundedAt: Date?
    @State private var authenticating = false
    @AppStorage("app.appearance") private var appearance = "system"
    @AppStorage("app.accent") private var accentHex = ""
    @AppStorage("app.color.text") private var textHex = ""
    @AppStorage("app.color.textSecondary") private var subHex = ""
    /// The readers zoom out of the cover that opened them (see ReaderZoom).
    @Namespace private var readerZoom

    var body: some View {
        @Bindable var app = app
        // Tapping the tab already on show comes through the binding with the same value.
        TabView(selection: Binding(get: { tab }, set: { new in
            if new == tab && new == "library" { app.libraryReselects += 1 }
            tab = new
        })) {
            LibraryTab()
                .tabItem { Label("Library", systemImage: "books.vertical") }
                .tag("library")
            UpdatesView()
                .tabItem { Label("Updates", systemImage: "sparkles") }
                .tag("updates")
            HistoryView()
                .tabItem { Label("History", systemImage: "clock") }
                .tag("history")
            BrowseView()
                .tabItem { Label("Browse", systemImage: "safari") }
                .tag("browse")
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag("settings")
        }
        .environment(\.readerZoom, readerZoom)
        // Closed by its close button, or from iOS 18 by the zoom transition's own swipe down;
        // either way the request goes back to nil and the system animates the close.
        .fullScreenCover(item: $app.readerRequest) { request in
            ReaderScreen(app: app, request: request)
                .environment(app)
                .readerZoomTransition(request.zoomSource, in: readerZoom)
        }
        .background {
            // A second full-screen presenter, on its own view so it never competes with the chapter reader's.
            Color.clear.fullScreenCover(item: $app.bookRequest) { request in
                BookReaderView(request: request)
                    .environment(app)
                    .readerZoomTransition(request.zoomSource, in: readerZoom)
            }
        }
        .overlay(alignment: .topLeading) { if app.isUITesting { PerfProbeView() } }
        .tint(accentHex.isEmpty ? nil : Color(hex: accentHex))
        .modifier(AppTextColors(main: textHex, sub: subHex))
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        // The lock lives in its own window above everything, so the reader, the book and any
        // sheet (all presented above this view) are covered too, in the app switcher as well.
        .onChange(of: LockState(shown: app.lockEnabled && (locked || obscured), locked: locked), initial: true) { _, state in
            LockCover.shared.update(state, unlock: unlock)
        }
        .sensoryFeedback(.success, trigger: locked) { old, new in old && !new }
        .task {
            if app.lockEnabled { unlock() } else { locked = false }
            app.downloads.resume()
            // Updates and History load alongside the library rather than when first opened.
            Task { await app.preloadFeeds() }
            await app.loadLibrary()
        }
        .onChange(of: app.openNovelFromPush) { _, id in if id != nil { tab = "library" } }
        .onChange(of: phase) { _, new in
            switch new {
            case .background:
                backgroundedAt = Date()
                if app.lockEnabled && app.lockGrace == 0 { locked = true }
            case .inactive:
                obscured = true // hide content in the app switcher
            case .active:
                // Only a real return from the background prompts. The Face ID sheet itself also
                // goes inactive and active, and must not re-prompt after a cancel.
                let returned = backgroundedAt != nil
                if app.lockEnabled, let since = backgroundedAt, Date().timeIntervalSince(since) > Double(app.lockGrace) { locked = true }
                backgroundedAt = nil
                obscured = false
                if returned && app.lockEnabled && locked { unlock() }
                Task { await app.outbox.drain(using: app.api) }
                Task { await app.refreshIfStale() }
                // The server upserts device tokens, so re-registering on each return keeps it current.
                if app.push.isRegistered { UIApplication.shared.registerForRemoteNotifications() }
            @unknown default: break
            }
        }
    }

    private func unlock() {
        guard app.lockEnabled else { locked = false; return }
        // One evaluation at a time; a cancel or failure leaves the Unlock button to try again.
        guard !authenticating else { return }
        authenticating = true
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Novelette") { ok, _ in
            DispatchQueue.main.async {
                authenticating = false
                if ok { locked = false }
            }
        }
    }
}

struct LockState: Equatable {
    let shown: Bool
    let locked: Bool
}

/// A window at alert level that holds the lock screen while the app is locked or in the switcher.
@MainActor
final class LockCover {
    static let shared = LockCover()
    private var window: UIWindow?
    /// Set while the locked screen is up: the window that was key and the keep-awake setting before it.
    private var previousKey: UIWindow?
    private var previousIdleDisabled: Bool?

    func update(_ state: LockState, unlock: @escaping () -> Void) {
        guard state.shown else {
            restoreAfterLock()
            guard let window else { return }
            UIView.animate(withDuration: 0.2, animations: { window.alpha = 0 }) { _ in
                // Shown again while fading: keep it.
                if window.alpha == 0 { window.isHidden = true }
            }
            return
        }
        if state.locked, previousIdleDisabled == nil {
            // Drop the keyboard (it would stay above the lock) and let the phone auto-lock meanwhile.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            previousKey = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows).first { $0.isKeyWindow && $0 !== window }
            previousIdleDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = false
        } else if !state.locked {
            restoreAfterLock()
        }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState != .unattached }
        guard let scene else { return }
        let window = self.window ?? UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        let host = UIHostingController(rootView: LockScreen(locked: state.locked, unlock: unlock))
        host.view.backgroundColor = .clear
        // Screen readers must not reach the app underneath.
        host.view.accessibilityViewIsModal = true
        window.rootViewController = host
        window.alpha = 1
        window.isHidden = false
        // Key window, so typing goes here and not to a field in the covered app.
        if state.locked { window.makeKey() }
        self.window = window
    }

    private func restoreAfterLock() {
        if let idle = previousIdleDisabled {
            UIApplication.shared.isIdleTimerDisabled = idle
            previousIdleDisabled = nil
        }
        if let key = previousKey { key.makeKey(); previousKey = nil }
    }
}

struct LockScreen: View {
    let locked: Bool
    let unlock: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThickMaterial).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Novelette is locked").font(.headline)
                if locked { Button("Unlock", action: unlock).glassProminentButton() }
            }
        }
    }
}

/// Main and sub text colours from Display & Theme; untouched when neither is set.
struct AppTextColors: ViewModifier {
    let main: String
    let sub: String
    func body(content: Content) -> some View {
        if main.isEmpty && sub.isEmpty {
            content
        } else {
            content.foregroundStyle(main.isEmpty ? Color.primary : Color(hex: main),
                                    sub.isEmpty ? Color.secondary : Color(hex: sub))
        }
    }
}
