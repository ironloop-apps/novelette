import SwiftUI
import UIKit
import LocalAuthentication
import Observation

/// The app lock (Settings → Require Face ID): locked at launch and after the grace period in the
/// background, and the content hidden in the app switcher. Driven by the scene delegate's
/// lifecycle callbacks, which it reads as SwiftUI's scene phases.
@MainActor
final class AppLock {
    private let app: AppModel
    private weak var scene: UIWindowScene?
    private var locked = true {
        didSet {
            // The unlock is felt, as Apple's apps confirm Face ID.
            if oldValue && !locked && app.lockEnabled { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            update()
        }
    }
    private var obscured = false { didSet { update() } }
    private var backgroundedAt: Date?
    private var authenticating = false
    private var started = false
    private var phase: ScenePhase = .inactive
    private var shown: LockState?

    init(app: AppModel, scene: UIWindowScene) {
        self.app = app
        self.scene = scene
        update()
        track()
    }

    /// Settings can turn the lock on or off at any time.
    private func track() {
        withObservationTracking {
            _ = app.lockEnabled
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.update()
                    self.track()
                }
            }
        }
    }

    /// The lock lives in its own window above everything, so the reader, the book and any sheet
    /// are covered too, in the app switcher as well.
    private func update() {
        let state = LockState(shown: app.lockEnabled && (locked || obscured), locked: locked)
        guard state != shown else { return }
        shown = state
        LockCover.shared.update(state, scene: scene) { [weak self] in self?.unlock() }
    }

    /// The scene's phase, from the scene delegate. Repeats of the same phase are ignored, as a
    /// SwiftUI onChange would.
    func phaseChanged(to new: ScenePhase) {
        guard new != phase else { return }
        phase = new
        switch new {
        case .background:
            backgroundedAt = Date()
            app.store.flush() // iOS may end the app without another word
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
            app.retrySignIn()
            app.push.tidy()
            Task { await app.returned() }
            // The server upserts device tokens, so re-registering on each return keeps it current.
            if app.push.isRegistered { UIApplication.shared.registerForRemoteNotifications() }
            // The first activation: ask for Face ID now that the app can show it.
            if !started {
                started = true
                if app.lockEnabled { unlock() } else { locked = false }
            }
        @unknown default: break
        }
    }

    private func unlock() {
        guard app.lockEnabled else { locked = false; return }
        // One evaluation at a time; a cancel or failure leaves the Unlock button to try again.
        guard !authenticating else { return }
        authenticating = true
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Novelette") { [weak self] ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.authenticating = false
                    if ok { self.locked = false }
                }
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

    /// `scene`: the scene to cover; without one, the first connected scene.
    func update(_ state: LockState, scene: UIWindowScene? = nil, unlock: @escaping () -> Void) {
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
        let scene = scene ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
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
            ScreenAwake.touched(on: idle)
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
