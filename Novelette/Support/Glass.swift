import SwiftUI

/// Liquid Glass where the system has it (iOS 26 and later), and the nearest older look
/// before that, so screens can ask for glass without checking the version each time.
extension View {
    /// A glass surface in `shape`; interactive surfaces react to touches, as buttons do.
    @ViewBuilder
    func glassSurface<S: Shape>(in shape: S, interactive: Bool = false, fallback: Material = .regularMaterial) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(fallback, in: shape)
        }
    }

    /// The glass button style for secondary actions, or the bordered one before iOS 26.
    @ViewBuilder
    func glassButton() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// The glass button style for the main action on a screen, or bordered-prominent before iOS 26.
    @ViewBuilder
    func glassProminentButton() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    /// The soft lift under a cover, as in Books. One shadow, so a grid of hundreds stays cheap.
    func coverShadow(radius: CGFloat = 6) -> some View {
        shadow(color: .black.opacity(0.22), radius: radius, x: 0, y: radius * 0.5)
    }

    /// A strip of controls pinned to the top of a scrolling screen: on iOS 26 a bar the
    /// content scrolls under with the system's soft edge; before that, the old bar material.
    @ViewBuilder
    func topBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0, content: bar)
        } else {
            safeAreaInset(edge: .top, spacing: 0) { bar().background(.bar) }
        }
    }
}
