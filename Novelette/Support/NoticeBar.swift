import SwiftUI
import UIKit
import Observation

/// Shows what the app has to say (see `AppModel.say`) at the foot of the screen, one at a time. In a window
/// of its own, so that it stays while the menu or sheet it was asked from closes. Never over an open chapter
/// or book: it waits until that is closed (see NoticeLine).
@MainActor
final class NoticePresenter {
    private let app: AppModel
    private weak var root: RootTabBarController?
    private var line = NoticeLine()
    private let bar = NoticeBarState()
    private var window: NoticeWindow?
    private var clock: Task<Void, Never>?
    private var again: Task<Void, Never>?

    init(app: AppModel, root: RootTabBarController) {
        self.app = app
        self.root = root
        bar.answered = { [weak self] id in self?.end(id) }
        look()
        track()
    }

    private func track() {
        withObservationTracking {
            _ = app.toSay; _ = app.readerRequest; _ = app.bookRequest; _ = app.scenePhase
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.look()
                    self.track()
                }
            }
        }
    }

    /// On its way out, a reader is still on the screen for a moment.
    private var readerIsUp: Bool {
        var top = root?.presentedViewController
        while let next = top {
            if next is ReaderHostingController { return true }
            top = next.presentedViewController
        }
        return false
    }

    private var isQuiet: Bool {
        app.readerRequest != nil || app.bookRequest != nil || app.scenePhase != .active || root?.viewIfLoaded?.window == nil
            || readerIsUp || LockCover.shared.isShown
    }

    private func look() {
        let quiet = isQuiet, news = app.toSay
        if !news.isEmpty { app.toSay = [] }
        for notice in news { line.say(notice, quiet: quiet) }
        line.turned(quiet: quiet)
        show()
        // Not everything it waits for tells of its end.
        again?.cancel()
        guard quiet, !line.waiting.isEmpty, app.readerRequest == nil, app.bookRequest == nil, app.scenePhase == .active else { return }
        again = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { self?.look() }
        }
    }

    private func end(_ id: UUID) {
        line.over(id, quiet: isQuiet)
        show()
    }

    private func show() {
        guard bar.notice?.id != line.shown?.id else { return }
        clock?.cancel()
        guard let notice = line.shown, let page = root?.view.window, let scene = page.windowScene else {
            bar.notice = nil
            bar.frame = .null
            clock = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                if !Task.isCancelled { self?.window?.isHidden = true }
            }
            return
        }
        let window = self.window ?? NoticeWindow(windowScene: scene)
        if self.window == nil {
            let host = UIHostingController(rootView: NoticeBar(state: bar).modifier(HostedAppStyle(app: app)))
            host.view.backgroundColor = .clear
            window.windowLevel = .normal + 1
            window.bar = bar
            window.rootViewController = host
            self.window = window
        }
        // As the app's own: its place on the screen, light or dark, and its colour.
        window.frame = page.frame
        window.overrideUserInterfaceStyle = page.overrideUserInterfaceStyle
        window.tintColor = page.tintColor
        bar.lift = lift(in: page)
        window.isHidden = false
        // There first without it, so that it comes in rather than being there at once.
        window.layoutIfNeeded()
        bar.notice = notice
        UIAccessibility.post(notification: .announcement, argument: notice.text)
        clock = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(notice.seconds * 1_000_000_000))
            if !Task.isCancelled { self?.end(notice.id) }
        }
    }

    /// How far the page on show ends above the screen's own edge: over its tab bar or toolbar.
    private func lift(in window: UIWindow) -> CGFloat {
        guard let root, root.presentedViewController == nil, let shown = root.shown else { return 0 }
        let page = (shown as? UINavigationController)?.topViewController ?? shown
        return max(0, (page.viewIfLoaded?.safeAreaInsets.bottom ?? 0) - window.safeAreaInsets.bottom)
    }
}

/// Lets every touch beside the bar through to the page, and leaves the keyboard to it.
private final class NoticeWindow: UIWindow {
    var bar: NoticeBarState?

    override var canBecomeKey: Bool { false }

    /// For VoiceOver as well, which would otherwise find nothing but this window under the finger.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let bar, bar.notice != nil else { return false }
        return bar.frame.contains(point)
    }
}

@MainActor
@Observable
final class NoticeBarState {
    var notice: ShownNotice?
    var lift: CGFloat = 0
    /// Where the bar is in its window.
    @ObservationIgnored var frame = CGRect.null
    @ObservationIgnored var answered: (UUID) -> Void = { _ in }
}

private struct NoticeBar: View {
    let state: NoticeBarState
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear
            if let notice = state.notice {
                bar(notice)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.frame = $0 }
                    .padding(.horizontal, 16)
                    .padding(.bottom, state.lift + 8)
                    .id(notice.id)
                    .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: state.notice?.id)
    }

    private func bar(_ notice: ShownNotice) -> some View {
        HStack(spacing: 12) {
            Text(notice.text).font(.subheadline).lineLimit(6).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("notice.text")
            if let undo = notice.undo {
                Spacer(minLength: 8)
                Button("Undo") {
                    undo()
                    state.answered(notice.id)
                }
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("notice.undo")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, notice.undo == nil ? 11 : 1)
        // A capsule for one line, and still a bar for several.
        .glassSurface(in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .contentShape(Rectangle())
        // In the way of what is under it: a tap puts it away.
        .onTapGesture { state.answered(notice.id) }
        .frame(maxWidth: 480)
    }
}
