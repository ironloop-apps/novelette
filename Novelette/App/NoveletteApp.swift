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
        .overlay {
            if app.lockEnabled && (locked || obscured) {
                LockScreen(locked: locked) { unlock() }
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: app.lockEnabled && (locked || obscured))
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
