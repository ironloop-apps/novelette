import SwiftUI

// Catch Up: the one way back into a book. The last chapters at once, the scene on the page while
// that is read, and the earlier volumes of a later one. Everything on it leads on: a chapter to its
// page, a name to the person's card. What comes in which order is decided in Core/CatchUp.swift.

struct CatchUpView: View {
    @Environment(\.dismiss) private var dismiss
    let session: BookAISession
    /// The earlier volumes, where this book has any.
    let series: SeriesRecap?
    let lost: BriefSession?
    /// Asks about the scene on the page, unless it was just explained.
    let ask: () -> Void
    /// The spine, with a line for each finished section.
    let order: [PublicationReadingOrderItem]
    let label: (Int) -> String?
    let people: BookPeople?
    let doors: PersonDoors
    var notebook: NotebookSession? = nil
    /// Read in at all.
    let begun: Bool
    /// From a book's page: the page of an earlier volume.
    var openVolume: ((String) -> Void)? = nil

    private var parts: [CatchUpLogic.Part] {
        CatchUpLogic.parts(on: Set(CatchUpLogic.features.filter(session.service.on)), hasRecap: RecapLogic.hasContent(session.previously),
                           series: SeriesLogic.state(series), begun: begun, questions: notebook?.questions?.hasAny == true)
    }

    var body: some View {
        let parts = self.parts
        NavigationStack {
            List {
                Group {
                    ForEach(parts) { part in
                        switch part {
                        case .chapters: chapters
                        case .scene: if let lost { SceneSection(session: lost, ask: ask, people: people, doors: doors) }
                        case .open: if let questions = notebook?.questions { OpenQuestions(questions: questions, label: label, jump: doors.jump) }
                        case .earlier: if let series { EarlierBooks(recap: series, open: openVolume) }
                        }
                    }
                }
                .readerCards()
            }
            .environment(\.defaultMinListRowHeight, 10)
            .accessibilityIdentifier("catchup.list")
            .overlay {
                if parts.isEmpty {
                    ContentUnavailableView("Nothing to Catch Up On", systemImage: "signpost.right",
                                           description: Text("Once you've started reading, this helps you back in."))
                }
            }
            .readerSurfaceInside()
            .navigationTitle("Catch Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("catchup.done")
                }
            }
        }
        // Something to read: half of it was hidden at half height.
        .toolSheet(half: false)
        .presentationDragIndicator(.visible)
        .answersOnScreen(BriefKind.lost.serverName)
        .onAppear { if parts.contains(.scene) { ask() } }
        // Who is around, for the cards of the names here.
        .task(id: people?.known.count) {
            await people?.look()
            await people?.ai.loadRelations()
        }
    }

    // MARK: Last chapters

    @ViewBuilder private var chapters: some View {
        if let previously = session.previously, RecapLogic.hasContent(previously) {
            Section {
                if let text = CatchUpLogic.together(previously) {
                    Text(text).lineSpacing(3).textSelection(.enabled).padding(.vertical, 2).accessibilityIdentifier("previously.text")
                }
                ForEach(CatchUpLogic.chapters(previously, order: order, label: label)) { chapter in
                    Button { doors.jump(nil, chapter.position) } label: { row(chapter) }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Opens the chapter. Your place is kept.")
                        .accessibilityIdentifier("catchup.chapter.\(chapter.position)")
                }
            } header: {
                Text(CatchUpLogic.Part.chapters.title).textCase(nil)
            } footer: {
                Text(RecapLogic.attribution(previously.model) + ". Only from the chapters you've finished. AI can make mistakes.")
                    .accessibilityIdentifier("previously.model")
            }
        } else {
            Section(CatchUpLogic.Part.chapters.title) {
                HStack(spacing: 10) {
                    if session.previouslyState == .loading { ProgressView().controlSize(.small) }
                    Text(session.previouslyState.reason(.recap)).font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if session.previouslyState == .offline || session.previouslyState == .failed {
                        Button("Try Again") { session.retryIfFailed() }.buttonStyle(.borderless).accessibilityIdentifier("ai.retry")
                    }
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("catchup.chapters.waiting")
            }
        }
    }

    private func row(_ chapter: CatchUpLogic.Chapter) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(chapter.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                if let text = chapter.text { Text(text).font(.subheadline).lineSpacing(2).foregroundStyle(Color.primary) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// A small heading in a card belongs to the row under it.
private struct CloseToNext: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.listRowInsets(.bottom, 0) } else { content }
    }
}

// MARK: This scene

/// Where the reader is, who is there and what led here: written while the rest is read.
private struct SceneSection: View {
    let session: BriefSession
    let ask: () -> Void
    let people: BookPeople?
    let doors: PersonDoors

    var body: some View {
        Section {
            if let brief = session.brief, let parts = brief.parts, !parts.isEmpty {
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    Text(part.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden, edges: .bottom)
                        .modifier(CloseToNext())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("brief.part.\(index)")
                    ForEach(Array(BriefLogic.lines(part.text).enumerated()), id: \.offset) { _, line in row(line, in: part) }
                }
            } else {
                waiting
            }
        } header: {
            Text(CatchUpLogic.Part.scene.title).textCase(nil)
        } footer: {
            if let brief = session.brief { BriefFooter(brief: brief, kind: session.kind) }
        }
    }

    @ViewBuilder private func row(_ line: BriefLogic.Line, in part: BookBrief.Part) -> some View {
        if case .item(let lead?, _) = line, let people, BriefLogic.namesPeople(part.title, lead) {
            NavigationLink { PersonPage(name: lead, people: people, doors: doors) } label: { BriefLineView(line: line) }
                .accessibilityIdentifier("brief.person.\(lead)")
        } else {
            BriefLineView(line: line)
        }
    }

    @ViewBuilder private var waiting: some View {
        if let message = session.message {
            VStack(alignment: .leading, spacing: 4) {
                Text(message).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("brief.error")
                if session.error != .status(403) {
                    Button("Try Again", action: ask).buttonStyle(.borderless).frame(minHeight: 44).accessibilityIdentifier("brief.retry")
                }
            }
        } else {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Reading back over the last pages. Usually under a minute.").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("brief.working")
        }
    }
}
