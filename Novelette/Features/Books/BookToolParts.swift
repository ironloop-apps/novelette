import SwiftUI

// Pieces the newer book tools share: an answer with its passages, the question field, and the
// ways in from a book's page.

/// The tools with a sheet of their own, over the page or from the book's page.
enum BookTool: String, Identifiable {
    case theories, timeline, world
    var id: String { rawValue }
}

/// The tools of a book already begun, in one line on its page: a row each would push the
/// description off the screen. The three most used come first (BookActions.strip).
struct BookToolStrip: View {
    let actions: [BookAction]
    let open: (BookAction) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(actions) { action in
                    Button { open(action) } label: {
                        Label(action.title(started: true), systemImage: action.icon)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .glassSurface(in: Capsule())
                    .contentShape(.hoverEffect, Capsule()).hoverEffect(.highlight)
                    .accessibilityIdentifier("bookdetail.\(action.rawValue)")
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
    }
}

extension BookTool {
    /// The sheet a strip or menu action opens, for the tools with a sheet of their own.
    init?(_ action: BookAction) {
        switch action {
        case .theories: self = .theories
        case .timeline: self = .timeline
        case .world: self = .world
        default: return nil
        }
    }
}

/// A book's ••• menu, on its page and in its reader: every action there is for the book, in
/// the groups BookActions gives, a divider between each as in Books. The one builder for both,
/// so the two can't drift apart; only the place they ask about differs.
struct BookActionsMenu: View {
    let sections: [BookActionSection]
    /// Read or Continue Reading.
    var started = true
    /// Over the Understand group: who wrote the texts in it, where there are any.
    var credit: String? = nil
    /// A short line under an entry: that something new waits. None is ever greyed: it opens, and
    /// what it opens says why it is empty.
    var detail: (BookAction) -> String? = { _ in nil }
    /// Read begins a finished book anew.
    var again = false
    let perform: (BookAction) -> Void

    var body: some View {
        ForEach(sections) { section in
            if section.group == .understand, let credit {
                Section(credit) { entries(section.actions) }
            } else {
                Section { entries(section.actions) }
            }
        }
    }

    private func entries(_ actions: [BookAction]) -> some View {
        ForEach(actions) { action in
            Button(role: action.destructive ? .destructive : nil) {
                perform(action)
            } label: {
                Label(action.title(started: started, again: again), systemImage: action.icon)
                if let line = detail(action) { Text(line) }
            }
            .accessibilityIdentifier("book.\(action.rawValue)")
        }
    }
}

extension BookOfflineState {
    /// The book's copy on this device, as the downloads have it.
    @MainActor
    static func of(_ book: Publication, in packages: BookPackages) -> BookOfflineState {
        if let job = packages.jobs[book.id] { return job.failed != nil ? .failed : .downloading }
        guard let installed = packages.installed[book.id] else { return .none }
        return installed.revisionId == book.activeRevisionId ? .current : .outdated
    }
}

/// An answer whose [1] marks open the passage they name.
struct CitedText: View {
    let segments: [AskLogic.Segment]
    /// Numbers with nothing to open: plain text, not links.
    var closed: Set<Int> = []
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
                if closed.contains(number) {
                    mark.foregroundColor = .secondary
                } else {
                    mark.foregroundColor = .accentColor
                    mark.link = URL(string: "novelette-cite://\(number)")
                }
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
        /// False: only named, there is no page to open.
        var opens = true
        var id: Int { number }
    }

    let chips: [Chip]
    let id: String
    let jump: (Int) -> Void

    static func chips(_ citations: [BookAnswer.Citation], label: (Int) -> String?) -> [Chip] {
        citations.map { cite in
            let own = cite.sectionLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Chip(number: cite.number, label: own.isEmpty ? cite.position.flatMap(label) ?? "Passage \(cite.number)" : own,
                        opens: cite.locator != nil || cite.position != nil)
        }
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    if chip.opens { button(chip) } else { name(chip) }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func name(_ chip: Chip) -> some View {
        Text("\(chip.number)  \(chip.label)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(minHeight: 44)
            .accessibilityLabel("\(chip.label), source \(chip.number)")
            .accessibilityIdentifier("\(id).source.\(chip.number)")
    }

    private func button(_ chip: Chip) -> some View {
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

/// One of a row that narrows a list down.
struct FilterChip: View {
    let title: String
    let active: Bool
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(active ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color.secondary.opacity(0.16), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(id)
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
                        .frame(width: 44, height: 44)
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

/// A tool as a row on a book's page, as Catch Up is on a later volume's.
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

/// Which kinds of answer have their sheet open: a notification about one of those has nothing to
/// add. Counted, as one sheet can open while another of its kind is still closing.
@MainActor
enum AnswersOnScreen {
    private static var open: [String: Int] = [:]
    /// Whether the open book has its own banner for an answer.
    static var announced: (@MainActor (String) -> Bool)?
    static func shows(_ type: String) -> Bool { (open[type] ?? 0) > 0 }
    static func change(_ type: String, by n: Int) { open[type] = max(0, (open[type] ?? 0) + n) }
}

extension View {
    func answersOnScreen(_ type: String) -> some View {
        onAppear { AnswersOnScreen.change(type, by: 1) }
            .onDisappear { AnswersOnScreen.change(type, by: -1) }
    }
}

/// A few words at the foot of the page that go by themselves.
struct PageNotice: View {
    let text: String

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Text(text)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .glassSurface(in: Capsule())
                .accessibilityIdentifier("book.notice")
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}
