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
            buttonStyle(.glassProminent).labelStyle(ButtonLabelStyle())
        } else {
            buttonStyle(.borderedProminent).labelStyle(ButtonLabelStyle())
        }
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

/// Icon and words side by side, the words of several under each other. A list sets them as far apart as
/// its own rows' are, and the more so the smaller they are.
struct CloseLabelStyle: LabelStyle {
    /// Room for the icon.
    var icon: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.frame(minWidth: icon)
            configuration.title
        }
    }
}

/// Icon and title in the button's own colour. In a list the system tints a label's icon with the
/// accent colour, which on a filled button is the colour behind it: the icon could not be seen.
struct ButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            configuration.title
        }
    }
}
