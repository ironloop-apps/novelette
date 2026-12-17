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
    @AppStorage("app.appearance") private var appearance = "system"
    @AppStorage("app.accent") private var accentHex = ""
    @AppStorage("app.color.text") private var textHex = ""
    @AppStorage("app.color.textSecondary") private var subHex = ""

    var body: some View {
        @Bindable var app = app
        TabView(selection: $tab) {
            LibraryView()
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
        .fullScreenCover(item: $app.readerRequest) { request in
            ReaderScreen(app: app, request: request)
                .environment(app)
                .pullToCloseBackground()
        }
        .background {
            // A second full-screen presenter, on its own view so it never competes with the chapter reader's.
            Color.clear.fullScreenCover(item: $app.bookRequest) { request in
                BookReaderView(request: request).environment(app).pullToCloseBackground()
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
                if app.lockEnabled, let since = backgroundedAt, Date().timeIntervalSince(since) > Double(app.lockGrace) { locked = true }
                backgroundedAt = nil
                obscured = false
                if app.lockEnabled && locked { unlock() }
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
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Novelette") { ok, _ in
            DispatchQueue.main.async { if ok { locked = false } }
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

    func update(_ state: LockState, unlock: @escaping () -> Void) {
        guard state.shown else {
            guard let window else { return }
            UIView.animate(withDuration: 0.2, animations: { window.alpha = 0 }) { _ in
                // Shown again while fading: keep it.
                if window.alpha == 0 { window.isHidden = true }
            }
            return
        }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState != .unattached }
        guard let scene else { return }
        let window = self.window ?? UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        let host = UIHostingController(rootView: LockScreen(locked: state.locked, unlock: unlock))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.alpha = 1
        window.isHidden = false
        self.window = window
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
