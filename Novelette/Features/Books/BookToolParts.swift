import SwiftUI

// Pieces the newer book tools share: an answer with its passages, the question field, and the
// ways in from a book's page.

/// The tools with a sheet of their own, over the page or from the book's page.
enum BookTool: String, Identifiable {
    case talk, theories, timeline
    var id: String { rawValue }
}

/// The tools of a book already begun, in one line on its page: a row each would push the
/// description off the screen.
struct BookToolStrip: View {
    let tools: [BookTool]
    let open: (BookTool) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(tools) { tool in
                    Button { open(tool) } label: {
                        Label(tool.title, systemImage: tool.icon)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .glassSurface(in: Capsule())
                    .accessibilityIdentifier("bookdetail.\(tool.rawValue)")
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
    }
}

extension BookTool {
    var title: String {
        switch self {
        case .talk: return "Talk About It"
        case .theories: return "My Theories"
        case .timeline: return "Timeline"
        }
    }
    var icon: String {
        switch self {
        case .talk: return "bubble.left.and.bubble.right"
        case .theories: return "lightbulb"
        case .timeline: return "calendar.day.timeline.left"
        }
    }
}

/// An answer whose [1] marks open the passage they name.
struct CitedText: View {
    let segments: [AskLogic.Segment]
    let jump: (Int) -> Void

    var body: some View {
        Text(text)
            .font(.body)
            .lineSpacing(3)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "novelette-cite", let number = url.host.flatMap(Int.init) else { return .systemAction }
                jump(number)
                return .handled
            })
    }

    private var text: AttributedString {
        var result = AttributedString()
        for segment in segments {
            switch segment {
            case .text(let words):
                result.append(AttributedString(words))
            case .citation(let number):
                var mark = AttributedString("[\(number)]")
                mark.font = .footnote.weight(.semibold)
                mark.foregroundColor = .accentColor
                mark.link = URL(string: "novelette-cite://\(number)")
                result.append(mark)
            }
        }
        return result
    }
}

/// The passages an answer names, in a row under it.
struct CitationChips: View {
    struct Chip: Identifiable {
        var number: Int
        var label: String
        var id: Int { number }
    }

    let chips: [Chip]
    let id: String
    let jump: (Int) -> Void

    static func chips(_ citations: [BookAnswer.Citation], label: (Int) -> String?) -> [Chip] {
        citations.map { cite in
            let own = cite.sectionLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Chip(number: cite.number, label: own.isEmpty ? cite.position.flatMap(label) ?? "Passage \(cite.number)" : own)
        }
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    Button { jump(chip.number) } label: {
                        HStack(spacing: 5) {
                            Text("\(chip.number)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                            Text(chip.label).font(.caption.weight(.medium)).lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Passage \(chip.number), \(chip.label)")
                    .accessibilityIdentifier("\(id).cite.\(chip.number)")
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

/// A growing text field with its send button, at the foot of a sheet.
struct ToolField: View {
    let prompt: String
    @Binding var text: String
    let limit: Int
    var busy = false
    var error: String? = nil
    var icon = "arrow.up.circle.fill"
    var sendLabel = "Send"
    let id: String
    var focus: FocusState<Bool>.Binding
    let send: () -> Void

    var body: some View {
        let count = text.trimmingCharacters(in: .whitespacesAndNewlines).count
        VStack(spacing: 6) {
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("\(id).error")
            }
            if count > limit {
                Text("\(count)/\(limit) characters")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(prompt, text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .focused(focus)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityIdentifier("\(id).field")
                Button(action: send) {
                    Image(systemName: icon)
                        .font(.title)
                        .frame(width: 44, height: 38)
                        .contentShape(Rectangle())
                }
                .disabled(count == 0 || count > limit || busy)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel(sendLabel)
                .accessibilityIdentifier("\(id).send")
            }
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .readerFieldBar()
    }
}

/// A tool as a row on a book's page, as The Story So Far is.
struct BookToolRow: View {
    let title: String
    let detail: String
    let icon: String
    let id: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}
