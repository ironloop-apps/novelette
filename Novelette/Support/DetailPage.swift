import SwiftUI

// The parts a book's page and a novel's page share on the iPad, so that they look alike.
// iPhone keeps its own arrangement on both.

enum DetailPage {
    /// The cover on a wide page, and on iPhone and in a narrow window.
    static func cover(wide: Bool) -> CGSize { wide ? CGSize(width: 220, height: 330) : CGSize(width: 112, height: 168) }
    static func gap(wide: Bool) -> CGFloat { wide ? 28 : 16 }
}

/// Read, Continue: as wide as the screen on iPhone, beside the cover no wider than a thumb needs.
struct ReadButtonLabel: View {
    let title: String
    let wide: Bool
    @ScaledMetric(relativeTo: .body) private var widest: CGFloat = 260
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if wide {
            // At the largest sizes on two lines rather than without its chapter.
            Label(title, systemImage: "book.fill").lineLimit(size.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.75)
                .frame(maxWidth: widest).padding(.vertical, 6)
        } else {
            Label(title, systemImage: "book.fill")
                .frame(maxWidth: .infinity).padding(.vertical, 4)
        }
    }
}

/// The top of a wide page: `head` (the cover, the title, the buttons) with `text` beside it, `tools`
/// under both; or one under the other, the tools before the text, where the window is too narrow for
/// two halves (see PageShape). One layout for both shapes: turning the iPad moves the parts, none is
/// made anew.
struct DetailColumns<Head: View, Tools: View, Words: View>: View {
    /// Whether there is, or is about to be, enough to read for a half of its own.
    let hasText: Bool
    let margin: CGFloat
    @ViewBuilder let head: Head
    /// Reaches from edge to edge.
    @ViewBuilder let tools: Tools
    @ViewBuilder let text: Words
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        DetailColumnsLayout(hasText: hasText, margin: margin, scale: scale) {
            VStack(alignment: .leading, spacing: 14) { head }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 14) { tools }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 14) { text }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct DetailColumnsLayout: Layout {
    let hasText: Bool
    let margin: CGFloat
    let scale: CGFloat
    private let spacing: CGFloat = 20

    /// Where head, tools and text go in `width`, and the height of it all.
    private func arrange(_ width: CGFloat, _ parts: Subviews) -> (frames: [CGRect], height: CGFloat) {
        guard parts.count == 3 else { return ([], 0) }
        let inner = max(0, width - margin * 2)
        func height(_ i: Int, _ width: CGFloat) -> CGFloat { parts[i].sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        if PageShape.besides(width: Double(inner), scale: Double(scale), hasText: hasText) {
            let gap = CGFloat(PageShape.gap), half = (inner - gap) / 2
            let head = height(0, half), text = height(2, half), tools = height(1, width)
            let top = max(head, text)
            return ([CGRect(x: margin, y: 0, width: half, height: head),
                     CGRect(x: 0, y: top + spacing, width: width, height: tools),
                     CGRect(x: margin + half + gap, y: 0, width: half, height: text)],
                    top + (tools > 0 ? spacing + tools : 0))
        }
        let line = CGFloat(PageShape.text(width: Double(inner), scale: Double(scale)))
        let head = height(0, inner), tools = height(1, width), text = height(2, line)
        var y = head
        let toolsY = y + (tools > 0 ? spacing : 0)
        y = toolsY + tools
        let textY = y + (text > 0 ? spacing : 0)
        return ([CGRect(x: margin, y: 0, width: inner, height: head),
                 CGRect(x: 0, y: toolsY, width: width, height: tools),
                 CGRect(x: margin, y: textY, width: line, height: text)],
                textY + text)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Asked for its least, best or greatest width, it says a phone's: it takes what it is given.
        let width = proposal.width.map { $0.isFinite ? $0 : 0 } ?? 0
        return CGSize(width: width, height: arrange(width > 0 ? width : 390, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (part, frame) in zip(subviews, arrange(bounds.width, subviews).frames) {
            part.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

extension View {
    /// A cover under the pointer lifts, as in the Library's grid.
    func coverHover(cornerRadius: CGFloat) -> some View {
        contentShape(.hoverEffect, RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)).hoverEffect(.lift)
    }
}
