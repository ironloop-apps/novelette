import SwiftUI

extension View {
    /// Reader bars take the page's own colour, as in Books, so Sepia stays sepia and Dark stays dark.
    /// A hairline in the text colour separates the bar from the page.
    func readerBar(_ palette: ReaderPalette, edge: VerticalEdge) -> some View {
        background {
            Color(palette.background).ignoresSafeArea(edges: edge == .top ? .top : .bottom)
        }
        .overlay(alignment: edge == .top ? .bottom : .top) {
            Rectangle().fill(Color(palette.text).opacity(0.12)).frame(height: 1 / UIScreen.main.scale)
        }
    }
}
