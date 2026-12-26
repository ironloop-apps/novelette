import SwiftUI
import UIKit

/// Says how large the window is, now and when it turns.
struct WindowSize: UIViewRepresentable {
    let changed: (CGSize) -> Void

    @MainActor static var now: CGSize {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.bounds.size ?? CGSize(width: 820, height: 1180)
    }

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.changed = changed }

    final class Probe: UIView {
        var changed: ((CGSize) -> Void)?
        private var last = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let size = window?.bounds.size, size != last else { return }
            last = size
            DispatchQueue.main.async { [weak self] in self?.changed?(size) }
        }
    }
}

/// What the window has room for (PageRoom), for every page alike.
@propertyWrapper
struct Room: DynamicProperty {
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    init() {}

    @MainActor var wrappedValue: PageRoom { PageRoom(width: app.isPad ? Double(app.windowWidth) : 0, scale: Double(scale)) }
}
