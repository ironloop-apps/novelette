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
        }
        .overlay {
            if app.lockEnabled && (locked || obscured) {
                LockScreen(locked: locked) { unlock() }
            }
        }
        .task {
            if app.lockEnabled { unlock() } else { locked = false }
            await app.loadLibrary()
        }
        .onChange(of: app.openNovelFromPush) { _, id in if id != nil { tab = "library" } }
        .onChange(of: phase) { _, new in
            switch new {
            case .background:
                if app.lockEnabled { locked = true }
            case .inactive:
                obscured = true // hide content in the app switcher
            case .active:
                obscured = false
                if app.lockEnabled && locked { unlock() }
                Task { await app.outbox.drain(using: app.api) }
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
                if locked { Button("Unlock", action: unlock).buttonStyle(.borderedProminent) }
            }
        }
    }
}
