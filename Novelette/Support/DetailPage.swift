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

/// The top of a wide page. The cover stands at the left, the title with the buttons beside it, and the tools
/// under both. What there is to read has the other half of a window that is wide enough for two; in a narrower
/// one it goes on under all that from the page's left edge, the description with `lines` beside it where both
/// can be read so. `tags` end it. One layout for both shapes: turning the iPad moves the parts, none is made anew.
struct DetailColumns<Cover: View, Info: View, Words: View, Lines: View, Tools: View, Tags: View>: View {
    @Room private var room: PageRoom
    /// Whether there is something to read for a half of its own.
    let hasText: Bool
    @ViewBuilder let cover: Cover
    /// A spacer in it keeps the buttons at the cover's foot.
    @ViewBuilder let info: Info
    @ViewBuilder let text: Words
    /// A few lines that may come late: under what is read by then.
    @ViewBuilder let lines: Lines
    @ViewBuilder let tools: Tools
    @ViewBuilder let tags: Tags

    var body: some View {
        DetailColumnsLayout(hasText: hasText, room: room) {
            part { cover }
            part { info }
            part { text }
            part { lines }
            part { tools }
            part { tags }
        }
    }

    private func part<Part: View>(@ViewBuilder _ content: () -> Part) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DetailColumnsLayout: Layout {
    let hasText: Bool
    let room: PageRoom

    /// Where the parts go in `width`, and the height of it all.
    private func arrange(_ width: CGFloat, _ parts: Subviews) -> (frames: [CGRect], height: CGFloat) {
        guard parts.count == 6 else { return ([], 0) }
        let margin = CGFloat(PageShape.margin), art = DetailPage.cover(wide: true).width, title = CGFloat(PageShape.cover)
        let inner = max(0, width - margin * 2)
        func height(_ i: Int, _ width: CGFloat) -> CGFloat { parts[i].sizeThatFits(ProposedViewSize(width: max(0, width), height: nil)).height }
        /// Under `y`, if there is anything of it.
        func under(_ y: CGFloat, _ height: CGFloat, _ gap: CGFloat = 14) -> (y: CGFloat, end: CGFloat) { height > 0 ? (y + gap, y + gap + height) : (y, y) }
        let cover = height(0, art)
        func toolsUnder(_ y: CGFloat, _ width: CGFloat) -> (y: CGFloat, end: CGFloat) { under(y, height(4, width), 20) }
        if PageRoom(width: Double(width), scale: room.scale).besides(hasText: hasText) {
            let gap = CGFloat(PageShape.gap), half = (inner - gap) / 2, right = margin + half + gap
            // The tools have the page's margins in them.
            let head = max(cover, height(1, half - title)), toolsWidth = half + margin * 2, tools = toolsUnder(head, toolsWidth)
            let lines = under(tools.end, height(3, half), 24), text = height(2, half), tags = under(text, height(5, half), 20)
            return ([rect(margin, 0, art, cover), rect(margin + title, 0, half - title, head), rect(right, 0, half, text),
                     rect(margin, lines.y, half, lines.end - lines.y), rect(0, tools.y, toolsWidth, tools.end - tools.y),
                     rect(right, tags.y, half, tags.end - tags.y)], max(lines.end, tags.end))
        }
        let beside = max(0, inner - title), head = max(cover, height(1, beside)), tools = toolsUnder(head, width)
        let hasLines = height(3, inner) > 0
        let (first, second) = PageShape.columns(width: Double(inner), scale: room.scale, both: hasText && hasLines)
        let text = under(tools.end, height(2, CGFloat(first)), 24)
        let lines = second > 0 ? under(tools.end, height(3, CGFloat(second)), 24) : under(text.end, height(3, inner), 24)
        let tags = under(max(text.end, lines.end), height(5, inner), 24)
        let linesWidth = second > 0 ? CGFloat(second) : inner
        return ([rect(margin, 0, art, cover), rect(margin + title, 0, beside, head), rect(margin, text.y, CGFloat(first), text.end - text.y),
                 rect(margin + inner - linesWidth, lines.y, linesWidth, lines.end - lines.y), rect(0, tools.y, width, tools.end - tools.y),
                 rect(margin, tags.y, inner, tags.end - tags.y)], tags.end)
    }

    private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Asked for its least, best or greatest width it takes what it is given, and is as tall as in the window.
        let width = proposal.width.map { $0.isFinite ? $0 : 0 } ?? 0
        return CGSize(width: width, height: arrange(width > 0 ? width : CGFloat(room.width), subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (part, frame) in zip(subviews, arrange(bounds.width, subviews).frames) {
            part.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// Over each of the two things to read on a wide page.
struct DetailHeading: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
}

/// Side by side as far as they fit, and on in the next line.
struct WrapLayout: Layout {
    var gap: CGFloat = 8

    private func arrange(_ width: CGFloat, _ parts: Subviews) -> (at: [CGPoint], size: CGSize) {
        var at: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for part in parts {
            let size = part.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width { x = 0; y += line + gap; line = 0 }
            at.append(CGPoint(x: x, y: y))
            x += size.width + gap
            line = max(line, size.height)
            widest = max(widest, x - gap)
        }
        return (at, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (part, at) in zip(subviews, arrange(bounds.width, subviews).at) {
            part.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

extension View {
    /// A cover under the pointer lifts, as in the Library's grid.
    func coverHover(cornerRadius: CGFloat) -> some View {
        contentShape(.hoverEffect, RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)).hoverEffect(.lift)
    }
}
