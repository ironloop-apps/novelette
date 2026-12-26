import SwiftUI

// What to Read Next: the shelf's own picks, and under them the unread books here compared, which take
// a while to come; or the picks for a mood. The state lives on BookShelves, so closing and reopening
// the sheet keeps the mood and goes on waiting for the real picks while quick suggestions are on screen.

@MainActor
@Observable
final class MoodPickSession {
    private let api: APIClient

    var state = MoodState()
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init(api: APIClient) {
        self.api = api
    }

    func pick(_ rawMood: String) {
        guard let valid = MoodLogic.validate(rawMood) else { return }
        requestTask?.cancel()
        pollTask?.cancel()
        pollTask = nil
        state.beginFetch(mood: valid)
        requestTask = Task { [weak self] in
            await self?.runInitialFetch(for: valid)
        }
    }

    func resumePollingIfNeeded() {
        guard state.shouldPoll, pollTask == nil || pollTask?.isCancelled == true else { return }
        ensurePolling()
    }

    func reset() {
        requestTask?.cancel()
        requestTask = nil
        pollTask?.cancel()
        pollTask = nil
        state = MoodState()
    }

    private func runInitialFetch(for mood: String) async {
        do {
            let response = try await api.pickByMood(mood: mood, limit: 8)
            guard !Task.isCancelled else { return }
            state.apply(response, for: mood)
            if state.shouldPoll {
                ensurePolling()
            }
        } catch is CancellationError {
        } catch APIError.status(429) {
            guard !Task.isCancelled, state.activeMood == mood else { return }
            state.apply(
                MoodPickResponse(mood: mood, items: [], pending: false, limited: true, error: "Too many picks this hour. Try again later."),
                for: mood
            )
        } catch {
            guard !Task.isCancelled else { return }
            state.applyFailure(errorMessage(for: error), for: mood)
        }
    }

    private func ensurePolling() {
        guard pollTask == nil || pollTask?.isCancelled == true, state.shouldPoll else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.state.shouldPoll else { break }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, self.state.shouldPoll else { break }
                let targetMood = self.state.activeMood
                do {
                    let response = try await self.api.pickByMood(mood: targetMood, limit: 8)
                    guard !Task.isCancelled else { break }
                    self.state.apply(response, for: targetMood)
                } catch is CancellationError {
                    break
                } catch APIError.status(429) {
                    guard !Task.isCancelled else { break }
                    self.state.apply(
                        MoodPickResponse(mood: targetMood, items: self.state.items, pending: false, limited: true, error: "Too many picks this hour. Try again later."),
                        for: targetMood
                    )
                    break
                } catch {
                    // Keep polling if quick suggestions are already displayed; otherwise surface the error.
                    if self.state.items.isEmpty {
                        self.state.applyFailure(self.errorMessage(for: error), for: targetMood)
                        break
                    }
                }
            }
            if !Task.isCancelled { self?.pollTask = nil }
        }
    }

    private func errorMessage(for error: Error) -> String {
        switch error as? APIError {
        case .network?: return "Can't connect right now."
        case .unauthorized?: return "Unauthorized — check the API key in Settings."
        case .status(501)?: return "Picking by mood isn't turned on."
        default: return "Couldn't pick books right now."
        }
    }
}

struct NextReadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    var openBook: ((Publication) -> Void)? = nil
    /// The field for a mood in one's own words is out.
    @State private var describing = false
    @FocusState private var typing: Bool
    /// The books compared as the sheet opened, which the shelf's picks leave out. Not those of a later
    /// answer: no row over the comparison goes as it comes.
    @State private var known: [BookBrief.Pick]?
    /// New Suggestions was tapped: what comes is brought into view.
    @State private var asked = false

    private var compares: Bool { app.shelves.shows(.nextRead) }
    private var moods: Bool { app.shelves.shows(.mood) }

    var body: some View {
        let session = app.shelves.nextRead, mood = app.shelves.mood
        let content = NextReadLogic.content(compares: compares, moods: moods, mood: mood.state.activeMood)
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                if moods { filter(mood) }
                switch content {
                case .compared:
                    others(without: known ?? [])
                    compared(session)
                case .mood: picks(mood)
                case .choose:
                    Section {
                        Text("Choose a mood, or describe what you feel like reading.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    others(without: [])
                }
            }
            .contentMargins(.top, moods ? 4 : nil, for: .scrollContent)
            .accessibilityIdentifier("next.list")
            .scrollDismissesKeyboard(.interactively)
            .answersOnScreen(BriefKind.nextRead.serverName)
            .onChange(of: session.working) { _, working in
                guard !working, asked else { return }
                asked = false
                guard content == .compared else { return }
                withAnimation { proxy.scrollTo(session.message == nil ? Self.comparison : Self.trouble, anchor: .top) }
            }
            }
            .navigationTitle(BriefKind.nextRead.title)
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
            .toolbar {
                if compares {
                    ToolbarItem(placement: .topBarLeading) {
                        if session.working, session.brief != nil, content == .compared {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel("Finding other suggestions…")
                                .accessibilityIdentifier("next.working")
                        } else {
                            Button { asked = true; app.shelves.compareNext(again: true) } label: { Label("New Suggestions", systemImage: "arrow.clockwise") }
                                .disabled(session.working || session.brief == nil || content != .compared)
                                .accessibilityIdentifier("next.again")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("next.done")
                }
            }
        }
        .presentationDetents([.large])
        .pageSheet()
        .onAppear {
            if compares { app.shelves.compareNext() }
            // The kept comparison is read as the next one is asked for.
            if known == nil { known = session.brief?.books ?? [] }
            mood.resumePollingIfNeeded()
        }
    }

    // MARK: The moods

    /// One at a time, over what they change; the chosen one tapped again takes it away.
    private func filter(_ session: MoodPickSession) -> some View {
        Group {
            Section {
                chips(session)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("mood.chips")
            }
            .modifier(EdgeToEdge())
            if describing { Section { field(session) } }
        }
        .listSectionSpacing(.compact)
    }

    /// The row of moods runs on under the sheet's edges.
    private struct EdgeToEdge: ViewModifier {
        func body(content: Content) -> some View {
            if #available(iOS 26, *) { content.listSectionMargins(.horizontal, 0) } else { content }
        }
    }

    private func chips(_ session: MoodPickSession) -> some View {
        let active = session.state.activeMood, own = MoodLogic.own(active)
        return ScrollViewReader { proxy in
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(own ?? "In Your Words", icon: "pencil", selected: own != nil, id: "mood.own") {
                    if own != nil { session.reset() } else { describing ? putAway() : describe() }
                }
                ForEach(Array(MoodLogic.presets.enumerated()), id: \.offset) { index, preset in
                    chip(preset, selected: active == preset, id: "mood.chip.\(index)") {
                        putAway()
                        if active == preset { session.reset() } else { session.pick(preset) }
                    }
                    .id(preset)
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        // The chosen one comes in whole.
        .onChange(of: active, initial: true) { _, mood in
            if !mood.isEmpty { withAnimation(.snappy) { proxy.scrollTo(mood, anchor: .center) } }
        }
        }
    }

    private func describe() {
        withAnimation(.snappy) { describing = true }
        // Once the field is there to take the keyboard.
        Task { try? await Task.sleep(nanoseconds: 100_000_000); typing = true }
    }

    private func putAway() {
        typing = false
        withAnimation(.snappy) { describing = false }
    }

    private func chip(_ title: String, icon: String? = nil, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                Text(title).lineLimit(1)
                if selected { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.14), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "Shows every book again" : "")
        .accessibilityIdentifier(id)
    }

    private func field(_ session: MoodPickSession) -> some View {
        @Bindable var session = session
        return HStack(spacing: 8) {
            TextField("What are you in the mood for?", text: $session.state.draft)
                .submitLabel(.search)
                .focused($typing)
                .onSubmit { find(session) }
                .accessibilityIdentifier("mood.field")
            if MoodLogic.validate(session.state.draft) != nil {
                Button { find(session) } label: {
                    Image(systemName: "arrow.right.circle.fill").font(.title2).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .padding(.vertical, -8)
                .accessibilityLabel("Find Books")
            }
        }
    }

    private func find(_ session: MoodPickSession) {
        guard MoodLogic.validate(session.state.draft) != nil else { return }
        session.pick(session.state.draft)
        putAway()
    }

    // MARK: Compared

    @ViewBuilder private func compared(_ session: BriefSession) -> some View {
        if let brief = session.brief {
            if let verdict = brief.parts?.first {
                Section(verdict.title) { Text(verdict.text).accessibilityIdentifier("next.verdict").id(Self.comparison) }
            }
            Section {
                ForEach(brief.books ?? []) { pick in NextPickRow(pick: pick) { dismiss(); openBook?($0) } }
            } footer: {
                BriefFooter(brief: brief, kind: .nextRead)
            }
            // Under the books, which stay where they are.
            if !session.working, let message = session.message {
                Section { Text(message).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("next.error").id(Self.trouble) }
            }
        } else {
            Section {
                BriefStatus(session: session, start: { app.shelves.compareNext() })
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
            .listRowBackground(Color.clear)
        }
    }
    private static let comparison = "comparison", trouble = "trouble"

    // MARK: From the shelf

    @ViewBuilder private func others(without compared: [BookBrief.Pick]) -> some View {
        let rest = NextReadLogic.others(app.shelves.nextShown, compared: compared)
        if !rest.isEmpty {
            Section {
                ForEach(rest, id: \.publicationId) { rec in
                    let book = app.shelves.book(rec.publicationId)
                    ShelfPickRow(title: book?.title ?? rec.title ?? "", cover: book?.cover ?? rec.cover, detail: book?.author ?? rec.author, reason: rec.reason) {
                        if let book { dismiss(); openBook?(book) }
                    }
                    .contextMenu {
                        Button { withAnimation { app.shelves.dismiss(book: rec.publicationId) } } label: { Label("Not Interested", systemImage: "hand.thumbsdown") }
                    }
                    .accessibilityIdentifier("next.shelf.\(rec.publicationId)")
                }
            } header: {
                Text("Next from Your Library").textCase(nil)
            } footer: {
                Text(RecapLogic.modelName(rest.first?.model).map { "Picked by AI · \($0)" } ?? "Picked by AI")
            }
        }
    }

    // MARK: For a mood

    @ViewBuilder private func picks(_ session: MoodPickSession) -> some View {
        let state = session.state
        if !state.items.isEmpty {
            Section {
                ForEach(Array(state.items.enumerated()), id: \.element.publicationId) { index, item in
                    let book = app.shelves.book(item.publicationId)
                    ShelfPickRow(title: item.title, cover: book?.cover ?? item.cover,
                                 detail: [book?.author ?? item.author, MoodLogic.hoursText(item.estHours)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                                 reason: item.reason) { open(item, cached: book) }
                        .accessibilityIdentifier("mood.pick.\(index)")
                }
            } header: {
                picksHeader(state)
            } footer: {
                if state.limited {
                    Text(state.serverError ?? "Too many picks this hour.")
                } else if state.fallback {
                    Text("The AI couldn't choose this time. Pick the mood again to retry.")
                }
            }
        } else {
            Section { waiting(session).frame(maxWidth: .infinity) }.listRowBackground(Color.clear)
        }
    }

    private func picksHeader(_ state: MoodState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(state.pending || state.fallback ? "Quick ideas" : "Picked for this mood")
                    .font(.headline)
                    .foregroundStyle(.primary)
                if state.pending { ProgressView().controlSize(.small).accessibilityIdentifier("mood.pending") }
            }
            Text(state.pending ? "Better picks are coming, usually in a few minutes"
                 : state.fallback ? "From your library, by length and tags"
                 : (RecapLogic.modelName(state.model).map { "Picked by AI · \($0)" } ?? "From your library"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .textCase(nil)
    }

    @ViewBuilder private func waiting(_ session: MoodPickSession) -> some View {
        switch session.state.phase {
        case .limited:
            ContentUnavailableView("Too Many Picks This Hour", systemImage: "hourglass",
                                   description: Text(session.state.serverError ?? "Too many picks this hour. Try again later."))
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Load Picks", systemImage: "books.vertical")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { session.pick(session.state.activeMood) }.glassButton()
            }
        case .idle, .ready:
            ContentUnavailableView("Nothing for This Mood", systemImage: "books.vertical", description: Text("None of the unread books here fits it."))
        case .loading, .pending:
            HStack(spacing: 10) {
                ProgressView()
                Text("Finding books for this mood…").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        }
    }

    private func open(_ item: MoodPickItem, cached: Publication?) {
        if let cached {
            dismiss()
            openBook?(cached)
            return
        }
        Task {
            guard let fetched = try? await app.api.publication(item.publicationId) else { return }
            dismiss()
            openBook?(fetched)
        }
    }
}

/// A book suggested without a comparison: its cover, and a line why.
private struct ShelfPickRow: View {
    let title: String
    let cover: String?
    let detail: String?
    let reason: String?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 12) {
                Color.clear.frame(width: 48, height: 72)
                    .overlay { CoverImage(url: cover, title: title) }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                        Text(reason.capitalizedFirst)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
